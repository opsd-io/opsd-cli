# frozen_string_literal: true

require "pathname"
require "shellwords"
require "yaml"
require "uri"

require_relative "kubernetes_module"

module OPSd
  class KubernetesLayerRenderer
    CHART_REPOSITORIES = {
      "cert-manager" => "https://charts.jetstack.io",
      "external-dns" => "https://kubernetes-sigs.github.io/external-dns/",
      "external-secrets" => "https://charts.external-secrets.io"
    }.freeze

    def initialize(workspace_root:)
      @workspace_root = Pathname(workspace_root)
    end

    def render(output_path, manifest)
      layers = manifest.kubernetes_layer_plan
      gitops_repository = manifest.gitops_repository
      layer_root = output_path.join("layers")
      layer_root.mkpath

      plan = {
        "apiVersion" => "opsd.io/layers/v1alpha1",
        "kind" => "LayerPlan",
        "status" => "planned",
        **manifest.kubernetes_layer_plan_data,
        "layers" => layers
      }
      output_path.join("opsd.layers.yaml").write(YAML.dump(plan))

      layers.each do |layer|
        layer_path = layer_root.join(layer.fetch("directory"))
        layer_path.mkpath
        layer_path.join("README.md").write(layer_readme(layer, gitops_repository:, manifest:))
      end

      sources = {}
      if manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "gateway-api")
        sources["cert-manager"] = helm_source("cert-manager") if gateway_tls_enabled?(manifest)
        generate_gateway_profiles(layer_root, manifest, sources["cert-manager"])
      end
      if manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "external-dns")
        sources["external-dns"] = helm_source("external-dns")
        generate_external_dns(layer_root, manifest, sources.fetch("external-dns"))
      end
      if manifest.kubernetes_external_secrets_enabled?
        sources["external-secrets"] = helm_source("external-secrets")
        write_helm_application(layer_root, "external-secrets", YAML.dump("installCRDs" => true), sources.fetch("external-secrets"))
      end
      generate_argocd_bootstrap(output_path, layers, gitops_repository:, sources:) if gitops_repository
    end

    private

    def layer_readme(layer, gitops_repository:, manifest:)
      generated_bootstrap = layer.fetch("id") == "bootstrap" && gitops_repository
      generated_gateways = layer.fetch("id") == "infrastructure" &&
                           %w[public private].any? { |profile| manifest.kubernetes_gateway_profile_enabled?(profile:) }
      generated_external_dns = layer.fetch("id") == "infrastructure" &&
                               manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "external-dns")
      generated_external_secrets = layer.fetch("id") == "infrastructure" && manifest.kubernetes_external_secrets_enabled?
      next_step = if generated_bootstrap
                    bootstrap_manifest_path = Shellwords.escape(
                      File.join(gitops_repository.fetch("environment_path"), "layers", "00-bootstrap", "argocd")
                    )
                    <<~DETAIL

                      Argo CD self-management resources are generated under `layers/00-bootstrap/argocd/`.
                      Commit this subtree beneath `#{gitops_repository.fetch("environment_path")}` in the
                      client repository so the root Application can reconcile it. The root Application
                      creates one automated Application per canonical layer; sync waves follow the
                      layer order (`00`, `10`, `20`, `30`, `40`).

                      ## Private Argo CD access

                      Seed the bootstrap project and root Application once, after committing the
                      generated subtree to the configured client repository:

                      ```sh
                      kubectl --context YOUR_CONTEXT apply -f #{bootstrap_manifest_path}/projects/bootstrap.yaml
                      kubectl --context YOUR_CONTEXT apply -f #{bootstrap_manifest_path}/root-application.yaml
                      ```

                      Argo CD is accessed through Kubernetes API port-forwarding; it is not exposed
                      publicly. From a workstation with a configured cluster context, run:

                      ```sh
                      kubectl --context YOUR_CONTEXT -n argocd port-forward svc/argocd-server 8080:443
                      ```

                      Then open `https://localhost:8080`. If the cluster API is reachable only through
                      the bastion, first establish the API tunnel described in `bastion-access.md`, then
                      run `kubectl port-forward` locally using the context configured for that tunnel.
                      Keep kubeconfig and Kubernetes credentials on the workstation; do not copy them
                      to the bastion.
                    DETAIL
                  elsif generated_external_dns
                    <<~DETAIL

                      ExternalDNS is configured under `layers/10-infrastructure/external-dns.yaml`. Set a unique TXT owner ID and domain filters in the OPSd manifest, then create the `external-dns` namespace Secret named in the component values with key `access-token` before syncing.
                    DETAIL
                  elsif generated_external_secrets
                    <<~DETAIL

                      External Secrets Operator is configured under `layers/10-infrastructure/external-secrets.yaml`. The operator is installed with its CRDs; create and label bootstrap credentials in the namespace of each `SecretStore`, then apply the `SecretStore` and `ExternalSecret` resources. See the [module integration guide](https://github.com/opsd-io/modules-kubernetes/blob/main/modules/infrastructure/external-secrets/README.md) for the experimental DigitalOcean Secrets Manager webhook example and its limitations.
                    DETAIL
                  elsif generated_gateways
                    if gitops_repository
                      <<~DETAIL

                        DOKS-managed Gateway resources are generated under `layers/10-infrastructure/gateways/`.
                        Commit this subtree beneath `#{gitops_repository.fetch("environment_path")}` in the
                        client repository so Argo CD can reconcile the enabled Gateway profiles.
                      DETAIL
                    else
                      "\nDOKS-managed Gateway resources are generated under `layers/10-infrastructure/gateways/`.\n"
                    end
                  else
                    workload_instructions(layer, manifest)
                  end

      <<~README
        # #{layer.fetch("name")}

        #{layer.fetch("description")}

        Status: #{layer.fetch("enabled") ? "enabled" : "disabled"}.
        #{next_step}
      README
    end

    def workload_instructions(layer, manifest)
      unless layer.fetch("id") == "applications" && manifest.kubernetes_component_enabled?(layer: "applications", component: "web-app")
        return "\nThis layer is planned in `opsd.layers.yaml` but is not generated yet.\n"
      end

      values = manifest.kubernetes_component_values(layer: "applications", component: "web-app")
      requirements = values.fetch("workloads").sort.map do |name, app|
        namespace = app.fetch("namespace", "default")
        dependencies = workload_dependencies(app)
        "- `#{namespace}/#{name}` requires #{dependencies.empty? ? 'no additional objects' : dependencies.join(', ')}."
      end

      <<~TEXT

        Review `workloads.yaml` before syncing this directory with Argo CD or applying it directly.
        Prepare the namespaces, Secrets, ConfigMaps and volume claims referenced by each workload.
        Keep credentials outside Git. Change the image tag or digest in the environment manifest
        and render again to update or roll back a workload.

        ## Workload dependencies

        #{requirements.join("\n")}
      TEXT
    end

    def workload_dependencies(app)
      dependencies = app.fetch("imagePullSecrets", []).map { |name| "pull Secret `#{name}`" }
      app.fetch("env", {}).each_value do |value|
        next if value.is_a?(String)

        type, ref = value.first
        kind = type == "secretKeyRef" ? "Secret" : "ConfigMap"
        dependencies << "#{kind} `#{ref.fetch('name')}` key `#{ref.fetch('key')}`"
      end
      dependencies << "PVC `#{app.dig('storage', 'existingClaim')}`" if app["storage"].is_a?(Hash)
      dependencies << "Gateway `default/opsd-#{app['gateway']}-gateway`" if app["gateway"]
      dependencies.uniq.sort
    end

    def generate_gateway_profiles(layer_root, manifest, source)
      values = manifest.kubernetes_gateway_values
      profiles = %w[public private].select { |profile| values.dig(profile, "enabled") == true }
      return if profiles.empty?

      output_path = layer_root.join("10-infrastructure", "gateways")
      output_path.mkpath
      profiles.each do |profile|
        profile_values = values.fetch(profile)
        output_path.join("#{profile}.yaml").write(YAML.dump(gateway_resource(profile, profile_values)))
      end

      tls_profiles = profiles.select do |profile|
        !blank?(values.dig(profile, "hostname"))
      end
      return if tls_profiles.empty?

      certificates_path = output_path.join("certificates")
      certificates_path.mkpath
      certificates_path.join("cert-manager.yaml").write(YAML.dump(helm_application("cert-manager", "crds:\n  enabled: true\n", source)))
      certificates_path.join("cluster-issuer.yaml").write(YAML.dump(gateway_cluster_issuer(values.fetch("acme"))))
      tls_profiles.each do |profile|
        profile_values = values.fetch(profile)
        certificates_path.join("#{profile}.yaml").write(YAML.dump(gateway_certificate(profile, profile_values)))
      end
    end

    def generate_external_dns(layer_root, manifest, source)
      values = manifest.kubernetes_external_dns_values
      domains = values.fetch("domain_filters")
      token_secret = values.fetch("token_secret_name", "digitalocean-dns")
      helm_values = {
        "sources" => %w[gateway-httproute service],
        "policy" => values.fetch("policy", "upsert-only"),
        "registry" => "txt",
        "txtOwnerId" => values.fetch("txt_owner_id"),
        "domainFilters" => domains,
        "provider" => {
          "name" => "webhook",
          "webhook" => {
            "image" => {
              "repository" => "ghcr.io/amoniacou/external-dns-digitalocean-webhook",
              "tag" => "1.0.4"
            },
            "env" => [
              {
                "name" => "DO_TOKEN",
                "valueFrom" => {
                  "secretKeyRef" => { "name" => token_secret, "key" => "access-token" }
                }
              },
              { "name" => "DO_DOMAIN_FILTER", "value" => domains.join(",") }
            ],
            "args" => ["--host=localhost", "--port=8080", "--health-host=0.0.0.0", "--health-port=8888"],
            "securityContext" => {
              "runAsUser" => 65532,
              "runAsGroup" => 65532,
              "runAsNonRoot" => true,
              "allowPrivilegeEscalation" => false,
              "readOnlyRootFilesystem" => true,
              "capabilities" => { "drop" => ["ALL"] }
            },
            "livenessProbe" => { "httpGet" => { "path" => "/healthz", "port" => 8888 } },
            "readinessProbe" => { "httpGet" => { "path" => "/healthz", "port" => 8888 } }
          }
        },
        "extraArgs" => { "webhook-provider-url" => "http://localhost:8080" }
      }
      write_helm_application(layer_root, "external-dns", YAML.dump(helm_values), source)
    end

    def write_helm_application(layer_root, name, values, source)
      path = layer_root.join("10-infrastructure", "#{name}.yaml")
      path.dirname.mkpath
      path.write(YAML.dump(helm_application(name, values, source)))
    end

    def gateway_resource(profile, profile_values = {})
      listeners = [
        {
          "name" => "http",
          "protocol" => "HTTP",
          "port" => 80,
          "allowedRoutes" => { "namespaces" => { "from" => "All" } }
        }
      ]
      unless blank?(profile_values["hostname"])
        listeners << {
          "name" => "https",
          "hostname" => profile_values.fetch("hostname"),
          "protocol" => "HTTPS",
          "port" => 443,
          "tls" => {
            "mode" => "Terminate",
            "certificateRefs" => [{ "kind" => "Secret", "name" => gateway_tls_secret_name(profile, profile_values) }]
          },
          "allowedRoutes" => { "namespaces" => { "from" => "All" } }
        }
      end
      gateway = {
        "apiVersion" => "gateway.networking.k8s.io/v1",
        "kind" => "Gateway",
        "metadata" => {
          "name" => "opsd-#{profile}-gateway",
          "namespace" => "default",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "2" },
          "labels" => {
            "app.kubernetes.io/managed-by" => "opsd",
            "opsd.io/profile" => profile
          }
        },
        "spec" => {
          "gatewayClassName" => "cilium",
          "listeners" => listeners
        }
      }
      if profile == "private"
        gateway.fetch("spec")["infrastructure"] = {
          "annotations" => { "service.beta.kubernetes.io/do-loadbalancer-network" => "INTERNAL" }
        }
      end
      gateway
    end

    def gateway_cluster_issuer(acme)
      {
        "apiVersion" => "cert-manager.io/v1",
        "kind" => "ClusterIssuer",
        "metadata" => {
          "name" => "opsd-letsencrypt",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "1" }
        },
        "spec" => {
          "acme" => {
            "email" => acme.fetch("email"),
            "server" => acme.fetch("server", "production") == "staging" ?
              "https://acme-staging-v02.api.letsencrypt.org/directory" :
              "https://acme-v02.api.letsencrypt.org/directory",
            "privateKeySecretRef" => { "name" => "opsd-letsencrypt-account" },
            "solvers" => [
              {
                "dns01" => {
                  "digitalocean" => {
                    "tokenSecretRef" => {
                      "name" => acme.fetch("dns_token_secret_name", "digitalocean-dns"),
                      "key" => "access-token"
                    }
                  }
                }
              }
            ]
          }
        }
      }
    end

    def helm_application(name, values, source)
      {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "Application",
        "metadata" => {
          "name" => "opsd-#{name}",
          "namespace" => "argocd",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "0" }
        },
        "spec" => {
          "project" => "infrastructure",
          "source" => {
            "repoURL" => source.fetch("repository"),
            "chart" => source.fetch("chart"),
            "targetRevision" => source.fetch("version"),
            "helm" => { "values" => values }
          },
          "destination" => {
            "server" => "https://kubernetes.default.svc",
            "namespace" => name
          },
          "syncPolicy" => {
            "automated" => { "prune" => true, "selfHeal" => true },
            "syncOptions" => ["CreateNamespace=true"]
          }
        }
      }
    end

    def helm_source(module_id)
      module_root = @workspace_root.join("modules", "kubernetes")
      module_root.glob("modules/**/module.yaml").each do |path|
        data = YAML.load_file(path)
        next unless data.dig("metadata", "id") == module_id

        KubernetesModule.new(data, source_path: path).validate!
        source = data.dig("spec", "source")
        raise "Kubernetes module #{module_id} must declare a Helm source" unless source.fetch("type") == "helm"

        repository = source["repository"]
        uri = URI.parse(repository) if repository.is_a?(String)
        unless uri.is_a?(URI::HTTPS) && uri.host && !uri.userinfo && !repository.match?(/[*?\[\]{}]/) && !uri.fragment
          raise "Kubernetes module #{module_id} requires a concrete HTTPS Helm repository"
        end
        return source
      rescue URI::InvalidURIError
        raise "Invalid Helm repository for Kubernetes module #{module_id}"
      end

      { "repository" => CHART_REPOSITORIES.fetch(module_id), "chart" => module_id, "version" => fallback_chart_version(module_id) }
    end

    def fallback_chart_version(module_id)
      {
        "cert-manager" => "v1.21.2",
        "external-dns" => "1.23.0",
        "external-secrets" => "2.12.0"
      }.fetch(module_id)
    end

    def gateway_certificate(profile, profile_values)
      {
        "apiVersion" => "cert-manager.io/v1",
        "kind" => "Certificate",
        "metadata" => {
          "name" => "opsd-#{profile}-gateway",
          "namespace" => "default",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "1" }
        },
        "spec" => {
          "secretName" => gateway_tls_secret_name(profile, profile_values),
          "dnsNames" => [profile_values.fetch("hostname")],
          "issuerRef" => { "name" => "opsd-letsencrypt", "kind" => "ClusterIssuer" }
        }
      }
    end

    def gateway_tls_secret_name(profile, profile_values)
      profile_values.fetch("tls_secret_name", "opsd-#{profile}-gateway-tls")
    end

    def gateway_tls_enabled?(manifest)
      %w[public private].any? do |profile|
        manifest.kubernetes_gateway_profile_enabled?(profile:) &&
          !blank?(manifest.kubernetes_gateway_values.dig(profile, "hostname"))
      end
    end

    def generate_argocd_bootstrap(output_path, layers, gitops_repository:, sources:)
      bootstrap_path = output_path.join("layers", "00-bootstrap", "argocd")
      projects_path = bootstrap_path.join("projects")
      projects_path.mkpath

      applications_path = bootstrap_path.join("applications")
      applications_path.mkpath

      repositories = [gitops_repository.fetch("repository_url")]
      infrastructure_repos = repositories | sources.values.map { |source| source.fetch("repository") }

      layers.each do |layer|
        project = argocd_project(layer, layer.fetch("id") == "infrastructure" ? infrastructure_repos : repositories)
        filename = "#{layer.fetch('id')}.yaml"
        projects_path.join(filename).write(YAML.dump(project))
        application = argocd_layer_application(layer, gitops_repository)
        applications_path.join(filename).write(YAML.dump(application))
      end
      bootstrap_path.join("argocd-cm.yaml").write(YAML.dump(argocd_application_health_config))

      root_application = {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "Application",
        "metadata" => {
          "name" => "opsd-root",
          "namespace" => "argocd",
          "labels" => {
            "app.kubernetes.io/managed-by" => "opsd",
            "opsd.io/layer" => "bootstrap"
          }
        },
        "spec" => {
          "project" => "bootstrap",
          "source" => {
            "repoURL" => gitops_repository.fetch("repository_url"),
            "targetRevision" => gitops_repository.fetch("revision"),
            "path" => File.join(gitops_repository.fetch("environment_path"), "layers", "00-bootstrap", "argocd"),
            "directory" => { "recurse" => true }
          },
          "destination" => {
            "server" => "https://kubernetes.default.svc",
            "namespace" => "argocd"
          },
          "syncPolicy" => {
            "automated" => {
              "prune" => true,
              "selfHeal" => true
            }
          }
        }
      }
      bootstrap_path.join("root-application.yaml").write(YAML.dump(root_application))
    end

    def argocd_layer_application(layer, gitops_repository)
      id = layer.fetch("id")
      directory = layer.fetch("directory")
      source = {
        "repoURL" => gitops_repository.fetch("repository_url"),
        "targetRevision" => gitops_repository.fetch("revision"),
        "path" => File.join(gitops_repository.fetch("environment_path"), "layers", directory),
        "directory" => { "recurse" => true }
      }
      # Keep bootstrap's AppProjects and child Applications owned by the root app.
      source.fetch("directory")["exclude"] = "argocd/**" if id == "bootstrap"

      {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "Application",
        "metadata" => {
          "name" => "opsd-#{id}",
          "namespace" => "argocd",
          "labels" => {
            "app.kubernetes.io/managed-by" => "opsd",
            "opsd.io/layer" => id
          },
          "annotations" => {
            "argocd.argoproj.io/sync-wave" => layer.fetch("order").to_s
          }
        },
        "spec" => {
          "project" => id,
          "source" => source,
          "destination" => {
            "server" => "https://kubernetes.default.svc",
            "namespace" => "argocd"
          },
          "syncPolicy" => {
            "automated" => {
              "prune" => true,
              "selfHeal" => true
            }
          }
        }
      }
    end

    def argocd_application_health_config
      {
        "apiVersion" => "v1",
        "kind" => "ConfigMap",
        "metadata" => {
          "name" => "argocd-cm",
          "namespace" => "argocd",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "-1" },
          "labels" => {
            "app.kubernetes.io/name" => "argocd-cm",
            "app.kubernetes.io/part-of" => "argocd",
            "app.kubernetes.io/managed-by" => "opsd"
          }
        },
        "data" => {
          "resource.customizations.health.argoproj.io_Application" => <<~LUA
            hs = {}
            hs.status = "Progressing"
            hs.message = ""
            if obj.status ~= nil and obj.status.health ~= nil then
              hs.status = obj.status.health.status
              if obj.status.health.message ~= nil then
                hs.message = obj.status.health.message
              end
            end
            return hs
          LUA
        }
      }
    end

    def argocd_project(layer, repositories)
      bootstrap = layer.fetch("id") == "bootstrap"
      project = {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "AppProject",
        "metadata" => {
          "name" => layer.fetch("id"),
          "namespace" => "argocd",
          "labels" => {
            "app.kubernetes.io/managed-by" => "opsd",
            "opsd.io/layer" => layer.fetch("id")
          }
        },
        "spec" => {
          "description" => layer.fetch("description"),
          "sourceRepos" => repositories,
          "destinations" => [
            {
              "server" => "https://kubernetes.default.svc",
              "namespace" => bootstrap ? "argocd" : "*"
            }
          ]
        }
      }
      if bootstrap
        project.fetch("spec")["clusterResourceWhitelist"] = [{ "group" => "argoproj.io", "kind" => "AppProject" }]
      else
        # Platform layers need cluster-scoped APIs such as CRDs and cluster roles.
        project.fetch("spec")["clusterResourceWhitelist"] = [{ "group" => "*", "kind" => "*" }]
      end
      project
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end
  end
end
