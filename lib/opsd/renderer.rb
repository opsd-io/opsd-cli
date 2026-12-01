# frozen_string_literal: true

require "pathname"
require "fileutils"
require "yaml"
require "erb"
require "json"
require "shellwords"

require_relative "composer_store"
require_relative "kubernetes_module"
require_relative "render_provider_catalog"

module OPSd
  class Renderer
    def initialize(app_root:, workspace_root:, render_provider_catalog: nil)
      @app_root = Pathname(app_root)
      @workspace_root = Pathname(workspace_root)
      @render_provider_catalog = render_provider_catalog || RenderProviderCatalog.new
    end

    def render(manifest, output_dir, module_lock: nil, module_source: nil)
      provider = provider_for(manifest.provider)
      ensure_provider_supported!(provider, manifest)
      @current_render_provider = provider

      scenario_id = scenario_id_for(manifest, provider: provider)
      output_path = Pathname(output_dir)
      raise "Refusing to overwrite existing directory: #{output_path}" if output_path.exist?

      FileUtils.mkdir_p(output_path.dirname)
      generate_scenario(output_path, manifest, scenario_id, provider: provider, module_source: module_source)
      generate_layer_plan(output_path, manifest) if manifest.family == "kubernetes"
      generate_bastion_handoff(output_path, manifest) if manifest.family == "kubernetes" && manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "bastion")

      tfvars_path = output_path.join("opsd.auto.tfvars")
      tfvars_path.write(render_tfvars(manifest, scenario_id, provider: provider))

      manifest_path = output_path.join("opsd.manifest.yaml")
      manifest_path.write(YAML.dump(manifest.data))

      unless module_lock.nil?
        lock_path = output_path.join("opsd.lock.yaml")
        lock_path.write(YAML.dump(module_lock))
      end

      scenario_id
    end

    private

    def ensure_provider_supported!(provider, manifest)
      return if provider

      available = @render_provider_catalog.supported_provider_names
      if available.empty?
        raise "Render currently supports no providers yet. Manifest provider: #{manifest.provider || 'unset'}"
      end

      if available.length == 1
        raise "Render currently supports only provider=#{available.first}. Manifest provider: #{manifest.provider || 'unset'}"
      end

      raise "Render currently supports providers: #{available.join(', ')}. Manifest provider: #{manifest.provider || 'unset'}"
    end

    def scenario_id_for(manifest, provider:)
      return composer_scenario_id_for(manifest) || family_kubernetes_scenario_id(manifest) if manifest.family == "kubernetes"

      raise "Unsupported family for the current provider catalog: #{manifest.family}"
    end

    def composer_scenario_id_for(manifest)
      return nil if blank?(manifest.composer_stack)

      scenario_id = composer_store.scenario_for_stack(provider: manifest.provider, id: manifest.composer_stack)
      raise "Composer stack not found for provider=#{manifest.provider}: #{manifest.composer_stack}" if scenario_id.nil?

      scenario_id
    end

    def generate_scenario(output_path, manifest, scenario_id, provider:, module_source: nil)
      output_path.mkpath

      case scenario_id
      when "kubernetes-foundation"
        generate_from_template(output_path, "kubernetes-foundation", manifest, provider: provider, module_source: module_source)
      else
        raise "No composer generator implemented for scenario: #{scenario_id}"
      end
    end

    def generate_from_template(output_path, template_name, manifest, provider:, module_source: nil)
      template_root = @app_root.join("composer", provider.template_namespace, "templates", template_name)
      module_package_root = @workspace_root.join("modules", provider.module_namespace).to_s
      stack_id = manifest.composer_stack || template_name

      main_tf = ERB.new(template_root.join("main.tf.erb").read, trim_mode: "-").result(binding)
      main_tf = externalize_module_sources(main_tf, module_source, module_package_root, output_path:)
      readme = ERB.new(template_root.join("README.md.erb").read, trim_mode: "-").result(binding)
      scenario_json = ERB.new(template_root.join("scenario.json.erb").read, trim_mode: "-").result(binding)

      output_path.join("main.tf").write(main_tf)
      output_path.join("variables.tf").write(template_root.join("variables.tf").read)
      output_path.join("outputs.tf").write(template_root.join("outputs.tf").read)
      output_path.join("README.md").write(readme)
      output_path.join("scenario.json").write(scenario_json)
      output_path.join("tofu.tfvars.example").write(template_root.join("tofu.tfvars.example").read)
    end

    def generate_layer_plan(output_path, manifest)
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

      generate_gateway_profiles(layer_root, manifest)
      generate_external_dns(layer_root, manifest) if manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "external-dns")
      generate_external_secrets(layer_root) if manifest.kubernetes_external_secrets_enabled?
      generate_argocd_bootstrap(output_path, manifest, gitops_repository:) if gitops_repository
    end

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
                    "\nThis layer is planned in `opsd.layers.yaml` but is not generated yet.\n"
                  end

      <<~README
        # #{layer.fetch("name")}

        #{layer.fetch("description")}

        Status: #{layer.fetch("enabled") ? "enabled" : "disabled"}.
        #{next_step}
      README
    end

    def generate_gateway_profiles(layer_root, manifest)
      profiles = %w[public private].select { |profile| manifest.kubernetes_gateway_profile_enabled?(profile:) }
      return if profiles.empty?

      output_path = layer_root.join("10-infrastructure", "gateways")
      output_path.mkpath
      profiles.each do |profile|
        profile_values = manifest.kubernetes_gateway_values.fetch(profile, {})
        output_path.join("#{profile}.yaml").write(YAML.dump(gateway_resource(profile, profile_values)))
      end

      tls_profiles = profiles.select do |profile|
        !blank?(manifest.kubernetes_gateway_values.dig(profile, "hostname"))
      end
      return if tls_profiles.empty?

      certificates_path = output_path.join("certificates")
      certificates_path.mkpath
      certificates_path.join("cert-manager.yaml").write(YAML.dump(cert_manager_application))
      certificates_path.join("cluster-issuer.yaml").write(YAML.dump(gateway_cluster_issuer(manifest.kubernetes_gateway_values.fetch("acme"))))
      tls_profiles.each do |profile|
        profile_values = manifest.kubernetes_gateway_values.fetch(profile)
        certificates_path.join("#{profile}.yaml").write(YAML.dump(gateway_certificate(profile, profile_values)))
      end
    end

    def generate_external_dns(layer_root, manifest)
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
      application = {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "Application",
        "metadata" => {
          "name" => "opsd-external-dns",
          "namespace" => "argocd",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "0" }
        },
        "spec" => {
          "project" => "infrastructure",
          "source" => {
            "repoURL" => helm_source("external-dns", repository: "https://kubernetes-sigs.github.io/external-dns/").fetch("repository"),
            "chart" => helm_source("external-dns", repository: "https://kubernetes-sigs.github.io/external-dns/").fetch("chart"),
            "targetRevision" => helm_source("external-dns", repository: "https://kubernetes-sigs.github.io/external-dns/").fetch("version"),
            "helm" => { "values" => YAML.dump(helm_values) }
          },
          "destination" => {
            "server" => "https://kubernetes.default.svc",
            "namespace" => "external-dns"
          },
          "syncPolicy" => {
            "automated" => { "prune" => true, "selfHeal" => true },
            "syncOptions" => ["CreateNamespace=true"]
          }
        }
      }
      output_path = layer_root.join("10-infrastructure", "external-dns.yaml")
      output_path.dirname.mkpath
      output_path.write(YAML.dump(application))
    end

    def generate_external_secrets(layer_root)
      application = {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "Application",
        "metadata" => {
          "name" => "opsd-external-secrets",
          "namespace" => "argocd",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "0" }
        },
        "spec" => {
          "project" => "infrastructure",
          "source" => {
            "repoURL" => helm_source("external-secrets", repository: "https://charts.external-secrets.io").fetch("repository"),
            "chart" => helm_source("external-secrets", repository: "https://charts.external-secrets.io").fetch("chart"),
            "targetRevision" => helm_source("external-secrets", repository: "https://charts.external-secrets.io").fetch("version"),
            "helm" => { "values" => YAML.dump("installCRDs" => true) }
          },
          "destination" => {
            "server" => "https://kubernetes.default.svc",
            "namespace" => "external-secrets"
          },
          "syncPolicy" => {
            "automated" => { "prune" => true, "selfHeal" => true },
            "syncOptions" => ["CreateNamespace=true"]
          }
        }
      }
      output_path = layer_root.join("10-infrastructure", "external-secrets.yaml")
      output_path.dirname.mkpath
      output_path.write(YAML.dump(application))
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

    def cert_manager_application
      {
        "apiVersion" => "argoproj.io/v1alpha1",
        "kind" => "Application",
        "metadata" => {
          "name" => "opsd-cert-manager",
          "namespace" => "argocd",
          "annotations" => { "argocd.argoproj.io/sync-wave" => "0" }
        },
        "spec" => {
          "project" => "infrastructure",
          "source" => {
            "repoURL" => helm_source("cert-manager", repository: "https://charts.jetstack.io").fetch("repository"),
            "chart" => helm_source("cert-manager", repository: "https://charts.jetstack.io").fetch("chart"),
            "targetRevision" => helm_source("cert-manager", repository: "https://charts.jetstack.io").fetch("version"),
            "helm" => { "values" => "crds:\n  enabled: true\n" }
          },
          "destination" => {
            "server" => "https://kubernetes.default.svc",
            "namespace" => "cert-manager"
          },
          "syncPolicy" => {
            "automated" => { "prune" => true, "selfHeal" => true },
            "syncOptions" => ["CreateNamespace=true"]
          }
        }
      }
    end

    def helm_source(module_id, repository:)
      module_root = @workspace_root.join("modules", "kubernetes")
      metadata_path = module_root.glob("modules/**/module.yaml").find do |path|
        data = YAML.load_file(path)
        data.dig("metadata", "id") == module_id
      end
      return { "repository" => repository, "chart" => module_id, "version" => fallback_chart_version(module_id) } unless metadata_path

      metadata = KubernetesModule.load(metadata_path)
      metadata.validate!
      source = metadata.data.dig("spec", "source")
      raise "Kubernetes module #{module_id} must declare a Helm source" unless source.fetch("type") == "helm"

      source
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

    def generate_argocd_bootstrap(output_path, manifest, gitops_repository:)
      bootstrap_path = output_path.join("layers", "00-bootstrap", "argocd")
      projects_path = bootstrap_path.join("projects")
      projects_path.mkpath

      manifest.kubernetes_layer_plan.each do |layer|
        project = argocd_project(
          layer,
          gitops_repository.fetch("repository_url"),
          allow_cert_manager: layer.fetch("id") == "infrastructure" &&
            gateway_tls_enabled?(manifest),
          allow_external_dns: layer.fetch("id") == "infrastructure" &&
            manifest.kubernetes_component_enabled?(layer: "infrastructure", component: "external-dns"),
          allow_external_secrets: layer.fetch("id") == "infrastructure" &&
            manifest.kubernetes_external_secrets_enabled?
        )
        filename = "#{layer.fetch('id')}.yaml"
        projects_path.join(filename).write(YAML.dump(project))
        application = argocd_layer_application(layer, gitops_repository)
        bootstrap_path.join("applications").mkpath
        bootstrap_path.join("applications", filename).write(YAML.dump(application))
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

    def argocd_project(layer, repository_url, allow_cert_manager: false, allow_external_dns: false, allow_external_secrets: false)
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
          "sourceRepos" => [repository_url, *(["https://charts.jetstack.io"] if allow_cert_manager), *(["https://kubernetes-sigs.github.io/external-dns/"] if allow_external_dns), *(["https://charts.external-secrets.io"] if allow_external_secrets)],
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

    def generate_bastion_handoff(output_path, manifest)
      config = manifest.kubernetes_component_values(layer: "infrastructure", component: "bastion")
      user = config.fetch("user", "bastion")
      key_descriptions = (Array(config["digitalocean_keys"]) + Array(config["authorized_keys"])).filter_map do |key|
        description = key.is_a?(Hash) ? key["description"] : nil
        description.is_a?(String) && !description.strip.empty? ? "- #{description}" : nil
      end
      key_summary = key_descriptions.empty? ? "- No additional key descriptions were provided." : key_descriptions.join("\n")
      output_path.join("bastion-access.md").write(<<~MARKDOWN)
        # Bastion access

        The bastion is provisioned with a Reserved IP and the non-root SSH user
        `#{user}`. The bastion does not receive a kubeconfig or Kubernetes
        credentials.

        Configured SSH keys:

        #{key_summary}

        Retrieve the address from the generated stack:

        ```sh
        BASTION_IP="$(tofu output -raw bastion_ip_address)"
        CLUSTER_HOST="$(tofu output -raw cluster_endpoint | sed -E 's#^https?://##; s#/$##')"
        ```

        ## Third-party SSH access

        To grant a third party access, add their **public** key to
        `spec.layers.infrastructure.components.bastion.values.authorized_keys`
        in the OPSd manifest and set a description that identifies its owner.
        Public keys can be reviewed and stored with the configuration. The
        third party keeps their private key on their own workstation; never
        send it to the operator or store it in the manifest, repository, or
        bastion.

        The key is installed for the configured bastion SSH user. It does not
        create a separate Linux account. Add the third party's source IP range
        to `ssh_allow_cidrs` as well, or the SSH firewall will reject the
        connection. They can connect with their own private key:

        ```sh
        ssh -i ~/.ssh/third_party_ed25519 #{user}@${BASTION_IP}
        ```

        For Kubernetes API access, keep kubeconfig on the workstation and use
        the local tunnel described below. To revoke access, remove the public
        key from the manifest and apply the updated configuration. This blocks
        new logins with that key; terminate any existing SSH session separately.

        Use a local tunnel when the Kubernetes API must be reached through the
        bastion:

        ```sh
        ssh -N -L 6443:${CLUSTER_HOST}:443 #{user}@${BASTION_IP}
        ```

        Keep the kubeconfig on the operator workstation, configure its API
        server as `https://127.0.0.1:6443`, and set `tls-server-name` to
        `${CLUSTER_HOST}` for the duration of the tunnel.

        ## Database tunnels

        Forward private database endpoints through the bastion. Replace the
        placeholders with the private endpoint and credentials for the target
        service:

        ```sh
        # PostgreSQL
        ssh -N -L 15432:PRIVATE_POSTGRES_HOST:5432 #{user}@${BASTION_IP}
        psql "postgresql://DB_USER@127.0.0.1:15432/DB_NAME"

        # MySQL
        ssh -N -L 13306:PRIVATE_MYSQL_HOST:3306 #{user}@${BASTION_IP}
        mysql --host=127.0.0.1 --port=13306 --user=DB_USER DB_NAME
        ```

        The private database hostname must resolve from the bastion's VPC.
        Database credentials are not stored on the bastion.

        ## Reusable SSH configuration

        Add a bastion alias to `~/.ssh/config`:

        ```sshconfig
        Host opsd-bastion
            HostName <BASTION_IP>
            User #{user}
            IdentityFile ~/.ssh/platform_ed25519
            IdentitiesOnly yes
            ExitOnForwardFailure yes
            ServerAliveInterval 60
        ```

        Then invoke the tunnels using the alias:

        ```sh
        ssh -N -L 6443:CLUSTER_API_HOST:443 opsd-bastion
        ssh -N -L 15432:PRIVATE_POSTGRES_HOST:5432 opsd-bastion
        ```

        The SSH firewall must allow the operator's source CIDR, and the DOKS
        control-plane firewall must allow the bastion's outbound public IPv4.
        The rendered firewall allows both the Droplet primary IPv4 and its
        Reserved IP.

        For other SSH-reachable private hosts, add a `ProxyJump` host:

        ```sshconfig
        Host private-host
            HostName <PRIVATE_HOST>
            User <REMOTE_USER>
            ProxyJump opsd-bastion
        ```

        Then connect with `ssh private-host`. The private host's SSH key stays
        on the workstation; the bastion does not receive it.
      MARKDOWN
    end

    def module_source_path(module_path, provider: @current_render_provider, module_source: nil)
      provider ||= @current_render_provider
      raise "Render provider is not configured" if provider.nil?

      return "#{@workspace_root.join("modules", provider.module_namespace).to_s}//#{module_path}" if module_source.nil?

      repo = normalize_repo_url(module_source[:repo] || module_source["repo"])
      version = module_source[:version] || module_source["version"]
      raise "module_source repo is required" if repo.nil? || repo.to_s.empty?
      raise "module_source version is required" if version.nil? || version.to_s.empty?

      "git::#{repo}//#{module_path}?ref=#{version}"
    end

    def externalize_module_sources(main_tf, module_source, module_package_root, output_path:)
      return main_tf if module_source.nil?

      repo = normalize_repo_url(module_source[:repo] || module_source["repo"])
      version = module_source[:version] || module_source["version"]
      return main_tf if repo.nil? || repo.to_s.empty? || version.nil? || version.to_s.empty?

      local_root = Regexp.escape(module_package_root.to_s)
      if module_source[:synced] || module_source["synced"]
        relative_root = Pathname(module_package_root).relative_path_from(Pathname(output_path).expand_path).to_s
        return main_tf.gsub(/#{local_root}\/\/(modules\/[^"\s]+)/) { "#{relative_root}/#{$1}" }
      end

      main_tf.gsub(/#{local_root}\/\/(modules\/[^\"\s]+)/) do
        "git::#{repo}//#{$1}?ref=#{version}"
      end
    end

    def normalize_repo_url(repo)
      repo = repo.to_s
      return repo if repo.empty?

      repo.sub(/\Agit@gitlab\.com:/, "https://gitlab.com/")
    end

    def render_tfvars(manifest, scenario_id, provider: nil)
      case scenario_id
      when "kubernetes-foundation"
        render_kubernetes_basic(manifest)
      else
        raise "Unsupported scenario for render: #{scenario_id}"
      end
    end

    def render_droplet_single(manifest)
      bootstrap = manifest.delivery["bootstrap"] || {}
      dns = manifest.exposure_dns
      public_ingress_ports = public_ingress_ports_payload(manifest)
      lines = []
      lines << %(digitalocean_token = "set-via-TF_VAR_digitalocean_token")
      lines << %(region               = "#{manifest.region}")
      lines << %(droplet_name_prefix  = "#{manifest.metadata_name}")
      lines << %(droplet_size         = "#{profile_value(manifest.workload_profile)}")
      lines << %(droplet_image        = "#{normalize_droplet_image(manifest.workload_image)}")
      lines << %(ssh_keys             = #{hcl_list(array_value(bootstrap["ssh_keys"]))})
      lines << %(volume_ids           = [])
      lines << %(user_data            = #{hcl_scalar(cloud_init_user_data(bootstrap))})
      lines << %(cloudinit_ssh_authorized_keys = #{hcl_list(cloudinit_authorized_keys(bootstrap))})
      lines << %(cloudinit_user                = "#{bootstrap["cloud_init_user"]}")
      lines << %(cloudinit_user_groups         = ["sudo"])
      lines << %(cloudinit_user_shell          = "/bin/bash")
      lines << %(cloudinit_user_sudo           = "ALL=(ALL) NOPASSWD:ALL")
      lines << %(cloudinit_user_lock_passwd    = true)
      lines << %(extra_nodes                   = #{hcl_list_of_objects(extra_nodes_payload(manifest))})
      lines << %(vpc_uuid                      = null)
      lines << %(tags                          = #{hcl_list(default_tags(manifest, "droplet-single-do-dns"))})
      lines << %(ipv6                          = false)
      lines << %(monitoring                    = true)
      lines << %(backups                       = true)
      lines << %(droplet_agent                 = true)
      lines << %(graceful_shutdown             = false)
      lines << %(resize_disk                   = true)
      lines << %(enable_reserved_ip = #{reserved_ip_enabled?(manifest)})
      lines << %(firewall_public_ingress_ports = #{hcl_list(public_ingress_ports)})
      lines << %(enable_dns           = #{dns["enabled"] == true})
      lines << %(create_dns_zone      = #{dns_manage_zone?(manifest)})
      lines << %(dns_zone_name_prefix = "#{manifest.metadata_name}")
      lines << %(dns_domain           = #{hcl_scalar(dns_domain_value(manifest))}) unless dns_manage_zone?(manifest)
      lines << %(dns_record_name      = "#{dns["record"] || "app"}")
      lines << %(dns_record_target_ref = #{hcl_scalar(dns["target_ref"])})
      lines << %(dns_ttl              = 300)
      lines << %(additional_dns_records = #{hcl_map_of_objects(additional_dns_records_payload(dns))})
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "#{default_project_purpose(manifest)}")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.join("\n") + "\n"
    end

    def render_droplet_single_with_database(manifest, engine:, fallback_scenario: nil)
      database = manifest.primary_database || {}
      database_config = manifest.primary_database_config
      bootstrap = manifest.delivery["bootstrap"] || {}
      dns = manifest.exposure_dns
      public_ingress_ports = public_ingress_ports_payload(manifest)
      version = engine == "postgres" ? database.fetch("version", "16") : database.fetch("version", "8")
      scenario_tag = fallback_scenario || (engine == "postgres" ? "droplet-managed-postgres-do-dns" : "droplet-managed-mysql-do-dns")

      lines = []
      lines << %(region = "#{manifest.region}")
      lines << ""
      lines << %(droplet_name_prefix = "#{manifest.metadata_name}")
      lines << %(droplet_size        = "#{profile_value(manifest.workload_profile)}")
      lines << %(droplet_image       = "#{normalize_droplet_image(manifest.workload_image)}")
      lines << %(ssh_keys            = #{hcl_list(array_value(bootstrap["ssh_keys"]))})
      lines << %(volume_ids          = [])
      lines << %(user_data          = #{hcl_scalar(cloud_init_user_data(bootstrap))})
      lines << %(extra_nodes         = #{hcl_list_of_objects(extra_nodes_payload(manifest))})
      lines << ""
      lines << %(tags = #{hcl_list(default_tags(manifest, scenario_tag))})
      lines << ""
      lines << %(cloudinit_ssh_authorized_keys = #{hcl_list(cloudinit_authorized_keys(bootstrap))})
      lines << %(cloudinit_user                = "#{bootstrap["cloud_init_user"]}")
      lines << %(cloudinit_user_groups         = ["sudo"])
      lines << %(cloudinit_user_shell          = "/bin/bash")
      lines << %(cloudinit_user_sudo           = "ALL=(ALL) NOPASSWD:ALL")
      lines << %(cloudinit_user_lock_passwd    = true)
      lines << ""
      lines << %(vpc_uuid = null)
      lines << ""
      lines << %(db_name_prefix    = "#{manifest.metadata_name}")
      lines << %(db_version        = "#{version}")
      lines << %(db_size           = "#{profile_value(database.fetch("profile", "db-s-1vcpu-1gb"))}")
      lines << %(db_node_count     = #{database_config.fetch("node_count", 1)})
      lines << %(db_database_name  = #{hcl_scalar(database_config.fetch("database_name", "app"))})
      lines << %(db_app_user_name  = #{hcl_scalar(database_config.fetch("app_user_name", "app"))})
      lines << ""
      lines << %(firewall_public_ingress_ports = #{hcl_list(public_ingress_ports)})
      lines << %(enable_dns           = #{dns["enabled"] == true})
      lines << %(create_dns_zone      = #{dns_manage_zone?(manifest)})
      lines << %(dns_zone_name_prefix = "#{manifest.metadata_name}")
      lines << %(dns_domain           = #{hcl_scalar(dns_domain_value(manifest))}) unless dns_manage_zone?(manifest)
      lines << %(dns_record_name      = "#{dns["record"] || "app"}")
      lines << %(dns_record_target_ref = #{hcl_scalar(dns["target_ref"])})
      lines << %(dns_ttl              = 300)
      lines << %(additional_dns_records = #{hcl_map_of_objects(additional_dns_records_payload(dns))})
      lines << ""
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "Web Application")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.compact.join("\n") + "\n"
    end

    def render_droplet_single_with_database_and_valkey(manifest)
      database = manifest.primary_database || {}
      database_config = manifest.primary_database_config
      cache = manifest.primary_cache || {}
      cache_config = manifest.primary_cache_config
      bootstrap = manifest.delivery["bootstrap"] || {}
      dns = manifest.exposure_dns
      public_ingress_ports = public_ingress_ports_payload(manifest)

      lines = []
      lines << %(region = "#{manifest.region}")
      lines << ""
      lines << %(droplet_name_prefix = "#{manifest.metadata_name}")
      lines << %(droplet_size        = "#{profile_value(manifest.workload_profile)}")
      lines << %(droplet_image       = "#{normalize_droplet_image(manifest.workload_image)}")
      lines << %(ssh_keys            = #{hcl_list(array_value(bootstrap["ssh_keys"]))})
      lines << %(volume_ids          = [])
      lines << %(user_data          = #{hcl_scalar(cloud_init_user_data(bootstrap))})
      lines << %(extra_nodes         = #{hcl_list_of_objects(extra_nodes_payload(manifest))})
      lines << ""
      lines << %(tags = #{hcl_list(default_tags(manifest, "droplet-managed-postgres-valkey-do-dns"))})
      lines << ""
      lines << %(cloudinit_ssh_authorized_keys = #{hcl_list(cloudinit_authorized_keys(bootstrap))})
      lines << %(cloudinit_user                = "#{bootstrap["cloud_init_user"]}")
      lines << %(cloudinit_user_groups         = ["sudo"])
      lines << %(cloudinit_user_shell          = "/bin/bash")
      lines << %(cloudinit_user_sudo           = "ALL=(ALL) NOPASSWD:ALL")
      lines << %(cloudinit_user_lock_passwd    = true)
      lines << ""
      lines << %(vpc_uuid = null)
      lines << ""
      lines << %(db_name_prefix    = "#{manifest.metadata_name}")
      lines << %(db_version        = "#{database.fetch("version", "16")}")
      lines << %(db_size           = "#{profile_value(database.fetch("profile", "db-s-1vcpu-1gb"))}")
      lines << %(db_node_count     = #{database_config.fetch("node_count", 1)})
      lines << %(db_database_name  = #{hcl_scalar(database_config.fetch("database_name", "app"))})
      lines << %(db_app_user_name  = #{hcl_scalar(database_config.fetch("app_user_name", "app"))})
      lines << ""
      lines << %(valkey_name_prefix = "#{manifest.metadata_name}")
      lines << %(valkey_version     = "7")
      lines << %(valkey_size        = "#{profile_value(cache.fetch("profile", "db-s-1vcpu-1gb"))}")
      lines << %(valkey_node_count  = #{cache_config.fetch("node_count", 1)})
      lines << %(valkey_eviction_policy = #{hcl_scalar(cache_config["eviction_policy"])})
      lines << ""
      lines << %(firewall_public_ingress_ports = #{hcl_list(public_ingress_ports)})
      lines << %(enable_dns           = #{dns["enabled"] == true})
      lines << %(create_dns_zone      = #{dns_manage_zone?(manifest)})
      lines << %(dns_zone_name_prefix = "#{manifest.metadata_name}")
      lines << %(dns_domain           = #{hcl_scalar(dns_domain_value(manifest))}) unless dns_manage_zone?(manifest)
      lines << %(dns_record_name      = "#{dns["record"] || "app"}")
      lines << %(dns_record_target_ref = #{hcl_scalar(dns["target_ref"])})
      lines << %(dns_ttl              = 300)
      lines << %(additional_dns_records = #{hcl_map_of_objects(additional_dns_records_payload(dns))})
      lines << ""
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "Web Application")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.compact.join("\n") + "\n"
    end

    def render_droplet_lb_with_database(manifest, engine:)
      database = manifest.primary_database || {}
      database_config = manifest.primary_database_config
      load_balancer = manifest.primary_public_load_balancer || {}
      bootstrap = manifest.delivery["bootstrap"] || {}
      dns = manifest.exposure_dns
      version = engine == "postgres" ? database.fetch("version", "16") : database.fetch("version", "8")
      forwarding_rules = load_balancer_forwarding_rules_payload(load_balancer, fallback_target_port: manifest.workload_port || 80)
      primary_rule = forwarding_rules.first || {}
      target_port = primary_rule.fetch("target_port", load_balancer.fetch("target_port", manifest.workload_port || 80))
      entry_port = primary_rule.fetch("entry_port", load_balancer.fetch("port", 80))
      entry_protocol = primary_rule.fetch("entry_protocol", load_balancer.fetch("protocol", "http"))
      target_protocol = primary_rule.fetch("target_protocol", load_balancer.fetch("target_protocol", "http"))
      tls = load_balancer_tls_payload(load_balancer)
      healthcheck_path = %w[tcp udp].include?(target_protocol.to_s.downcase) ? nil : "/"

      lines = []
      lines << %(region = "#{manifest.region}")
      lines << ""
      lines << %(app_node_count      = #{manifest.workload_instances || 1})
      lines << %(droplet_name_prefix = "#{manifest.metadata_name}")
      lines << %(droplet_size        = "#{profile_value(manifest.workload_profile)}")
      lines << %(droplet_image       = "#{normalize_droplet_image(manifest.workload_image)}")
      lines << %(ssh_keys            = #{hcl_list(array_value(bootstrap["ssh_keys"]))})
      lines << %(volume_ids          = [])
      lines << %(user_data          = #{hcl_scalar(cloud_init_user_data(bootstrap))})
      lines << %(extra_nodes         = #{hcl_list_of_objects(extra_nodes_payload(manifest))})
      lines << ""
      lines << %(tags = #{hcl_list(default_tags(manifest, engine == "postgres" ? "droplet-lb-managed-postgres-do-dns" : "droplet-lb-managed-mysql-do-dns"))})
      lines << ""
      lines << %(cloudinit_ssh_authorized_keys = #{hcl_list(cloudinit_authorized_keys(bootstrap))})
      lines << %(cloudinit_user                = "#{bootstrap["cloud_init_user"]}")
      lines << %(cloudinit_user_groups         = ["sudo"])
      lines << %(cloudinit_user_shell          = "/bin/bash")
      lines << %(cloudinit_user_sudo           = "ALL=(ALL) NOPASSWD:ALL")
      lines << %(cloudinit_user_lock_passwd    = true)
      lines << ""
      lines << %(vpc_uuid = null)
      lines << ""
      lines << %(lb_name_prefix            = "#{manifest.metadata_name}")
      lines << %(lb_entry_protocol         = "#{entry_protocol}")
      lines << %(lb_entry_port             = #{entry_port})
      lines << %(lb_target_protocol        = "#{target_protocol}")
      lines << %(lb_target_port            = #{target_port})
      lines << %(lb_certificate_mode      = #{hcl_scalar(tls["mode"])})
      lines << %(lb_certificate_name      = #{hcl_scalar(tls["name"])})
      lines << %(lb_certificate_domains   = #{hcl_list(tls["domains"])})
      lines << %(lb_healthcheck_path       = #{hcl_scalar(healthcheck_path)})
      lines << %(lb_redirect_http_to_https = false)
      lines << ""
      lines << %(db_name_prefix    = "#{manifest.metadata_name}")
      lines << %(db_version        = "#{version}")
      lines << %(db_size           = "#{profile_value(database.fetch("profile", "db-s-1vcpu-1gb"))}")
      lines << %(db_node_count     = #{database_config.fetch("node_count", 1)})
      lines << %(db_database_name  = #{hcl_scalar(database_config.fetch("database_name", "app"))})
      lines << %(db_app_user_name  = #{hcl_scalar(database_config.fetch("app_user_name", "app"))})
      lines << ""
      lines << %(enable_dns           = #{dns["enabled"] == true})
      lines << %(create_dns_zone      = #{dns_manage_zone?(manifest)})
      lines << %(dns_zone_name_prefix = "#{manifest.metadata_name}")
      lines << %(dns_domain           = #{hcl_scalar(dns_domain_value(manifest))}) unless dns_manage_zone?(manifest)
      lines << %(dns_record_name      = "#{dns["record"] || "app"}")
      lines << %(dns_record_target_ref = #{hcl_scalar(dns["target_ref"])})
      lines << %(dns_ttl              = 300)
      lines << %(lb_forwarding_rules  = #{hcl_list_of_objects(forwarding_rules)})
      lines << %(additional_dns_records = #{hcl_map_of_objects(additional_dns_records_payload(dns))})
      lines << ""
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "Web Application")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.compact.join("\n") + "\n"
    end

    def render_kubernetes_basic(manifest)
      config = manifest.primary_kubernetes_config
      lines = []
      lines << %(digitalocean_token = "set-via-TF_VAR_digitalocean_token")
      lines << ""
      lines << %(cluster_name        = "#{manifest.metadata_name}")
      lines << %(region              = "#{manifest.region}")
      lines << %(kubernetes_version  = #{hcl_scalar(config.fetch("kubernetes_version", "latest"))})
      lines << %(cluster_tags        = #{hcl_list(default_tags(manifest, "kubernetes-basic"))})
      lines << %(auto_upgrade        = #{config.fetch("auto_upgrade", true)})
      lines << %(surge_upgrade       = #{config.fetch("surge_upgrade", true)})
      lines << %(ha                  = #{config.fetch("ha", false)})
      lines << ""
      lines << %(create_vpc      = #{config.fetch("create_vpc", true)})
      lines << %(vpc_uuid        = #{hcl_scalar(config["vpc_uuid"])})
      lines << %(vpc_name        = "#{manifest.metadata_name}-vpc")
      lines << %(vpc_description = "#{default_project_description(manifest)} VPC")
      lines << %(vpc_ip_range    = #{hcl_scalar(config["vpc_ip_range"])})
      lines << %(cluster_subnet  = #{hcl_scalar(config["cluster_subnet"])})
      lines << %(service_subnet  = #{hcl_scalar(config["service_subnet"])})
      lines << ""
      lines << %(node_pool_name  = #{hcl_scalar(config.fetch("node_pool_name", "default"))})
      lines << %(node_size       = #{hcl_scalar(config.fetch("node_size", profile_value(manifest.workload_profile)))})
      lines << %(node_count      = #{config.fetch("node_count", 1)})
      lines << %(node_auto_scale = #{config.fetch("node_auto_scale", false)})
      lines << %(node_min_nodes  = #{config.fetch("node_min_nodes", 1)})
      lines << %(node_max_nodes  = #{config.fetch("node_max_nodes", 3)})
      lines << %(node_tags       = #{hcl_list(config.fetch("node_tags", manifest.dig("metadata", "tags") || []))})
      lines << %(node_labels     = #{hcl_map(config.fetch("node_labels", manifest.dig("metadata", "labels") || {}))})
      lines << ""
      lines << %(maintenance_day        = #{hcl_scalar(config["maintenance_day"])})
      lines << %(maintenance_start_time = #{hcl_scalar(config["maintenance_start_time"])})
      lines << %(maintenance_duration   = #{hcl_scalar(config["maintenance_duration"])})
      lines << ""
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "#{default_project_purpose(manifest)}")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.join("\n") + "\n"
    end

    def render_kubernetes_registry_basic(manifest)
      config = manifest.primary_kubernetes_config
      lines = []
      lines << %(digitalocean_token = "set-via-TF_VAR_digitalocean_token")
      lines << ""
      lines << %(cluster_name        = "#{manifest.metadata_name}")
      lines << %(region              = "#{manifest.region}")
      lines << %(kubernetes_version  = #{hcl_scalar(config.fetch("kubernetes_version", "latest"))})
      lines << %(cluster_tags        = #{hcl_list(default_tags(manifest, "kubernetes-registry-basic"))})
      lines << %(auto_upgrade        = #{config.fetch("auto_upgrade", true)})
      lines << %(surge_upgrade       = #{config.fetch("surge_upgrade", true)})
      lines << %(ha                  = #{config.fetch("ha", false)})
      lines << ""
      lines << %(create_vpc      = #{config.fetch("create_vpc", true)})
      lines << %(vpc_uuid        = #{hcl_scalar(config["vpc_uuid"])})
      lines << %(vpc_name        = "#{manifest.metadata_name}-vpc")
      lines << %(vpc_description = "#{default_project_description(manifest)} VPC")
      lines << %(vpc_ip_range    = #{hcl_scalar(config["vpc_ip_range"])})
      lines << %(cluster_subnet  = #{hcl_scalar(config["cluster_subnet"])})
      lines << %(service_subnet  = #{hcl_scalar(config["service_subnet"])})
      lines << ""
      lines << %(node_pool_name  = #{hcl_scalar(config.fetch("node_pool_name", "default"))})
      lines << %(node_size       = #{hcl_scalar(config.fetch("node_size", profile_value(manifest.workload_profile)))})
      lines << %(node_count      = #{config.fetch("node_count", 1)})
      lines << %(node_auto_scale = #{config.fetch("node_auto_scale", false)})
      lines << %(node_min_nodes  = #{config.fetch("node_min_nodes", 1)})
      lines << %(node_max_nodes  = #{config.fetch("node_max_nodes", 3)})
      lines << %(node_tags       = #{hcl_list(config.fetch("node_tags", manifest.dig("metadata", "tags") || []))})
      lines << %(node_labels     = #{hcl_map(config.fetch("node_labels", manifest.dig("metadata", "labels") || {}))})
      lines << ""
      lines << %(maintenance_day        = #{hcl_scalar(config["maintenance_day"])})
      lines << %(maintenance_start_time = #{hcl_scalar(config["maintenance_start_time"])})
      lines << %(maintenance_duration   = #{hcl_scalar(config["maintenance_duration"])})
      lines << ""
      lines << %(registry_name_prefix   = "opsdreg")
      lines << %(subscription_tier_slug = "starter")
      lines << %(registry_region        = null)
      lines << ""
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "#{default_project_purpose(manifest)}")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.join("\n") + "\n"
    end

    def render_spaces_only(manifest)
      storage_config = manifest.primary_object_storage_config
      lines = []
      lines << %(digitalocean_token = "set-via-TF_VAR_digitalocean_token")
      lines << %(bucket_name_prefix  = "#{manifest.metadata_name}")
      lines << %(region              = "#{manifest.region}")
      lines << %(acl                 = #{hcl_scalar(storage_config.fetch("acl", "private"))})
      lines << %(force_destroy       = #{storage_config.fetch("force_destroy", true)})
      lines << %(versioning_enabled  = #{storage_config.fetch("versioning_enabled", true)})
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "Web Site")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.join("\n") + "\n"
    end

    def render_spaces_cdn(manifest)
      storage_config = manifest.primary_object_storage_config
      cdn_config = manifest.primary_cdn_config
      lines = []
      lines << %(digitalocean_token  = "set-via-TF_VAR_digitalocean_token")
      lines << %(bucket_name_prefix  = "#{manifest.metadata_name}")
      lines << %(region              = "#{manifest.region}")
      lines << %(acl                 = #{hcl_scalar(storage_config.fetch("acl", "private"))})
      lines << %(force_destroy       = #{storage_config.fetch("force_destroy", true)})
      lines << %(versioning_enabled  = #{storage_config.fetch("versioning_enabled", true)})
      lines << %(cdn_ttl             = #{cdn_config.fetch("ttl", 3600)})
      lines << %(cdn_custom_domain  = #{hcl_scalar(cdn_config["custom_domain"])})
      lines << %(cdn_certificate_name = #{hcl_scalar(cdn_config["certificate_name"])})
      dns = manifest.exposure_dns
      lines << %(enable_dns_cname    = #{dns["enabled"] == true})
      lines << %(create_dns_zone     = #{dns_manage_zone?(manifest)})
      lines << %(dns_zone_name_prefix = "#{manifest.metadata_name}")
      lines << %(dns_domain          = #{hcl_scalar(dns_domain_value(manifest))}) unless dns_manage_zone?(manifest)
      lines << %(dns_record_name     = "#{dns["record"] || "assets"}")
      lines << %(dns_ttl             = 300)
      lines << %(additional_dns_records = #{hcl_map_of_objects(additional_dns_records_payload(dns))})
      lines << %(project_name        = "#{manifest.metadata_name}")
      lines << %(project_description = "#{default_project_description(manifest)}")
      lines << %(project_purpose     = "Web Site")
      lines << %(project_environment = "#{capitalize(manifest.environment)}")
      lines.compact.join("\n") + "\n"
    end

    def hcl_map(hash)
      return "{}" if hash.empty?

      body = hash.map do |key, value|
        %(  #{key} = #{hcl_scalar(value)})
      end.join("\n")
      "{\n#{body}\n}"
    end

    def hcl_list(items)
      "[" + items.map { |item| hcl_scalar(item) }.join(", ") + "]"
    end

    def hcl_object(hash, indent: 0)
      outer_indent = " " * indent
      inner_indent = " " * (indent + 2)
      body = hash.map do |key, value|
        %(#{inner_indent}#{key} = #{hcl_value(value, indent: indent + 2)})
      end.join("\n")
      "{\n#{body}\n#{outer_indent}}"
    end

    def hcl_list_of_objects(items)
      return "[]" if items.empty?

      body = items.map { |item| hcl_object(item, indent: 2) }.join(",\n")
      "[\n#{body}\n]"
    end

    def hcl_map_of_objects(hash)
      return "{}" if hash.empty?

      body = hash.map do |key, value|
        %(  #{key} = #{hcl_object(value, indent: 2)})
      end.join("\n")
      "{\n#{body}\n}"
    end

    def hcl_scalar(value)
      case value
      when nil
        "null"
      when true, false
        value.to_s
      when Integer
        value.to_s
      else
        JSON.generate(value.to_s)
      end
    end

    def hcl_value(value, indent: 0)
      case value
      when Array
        hcl_list(value)
      when Hash
        hcl_object(value, indent: indent)
      else
        hcl_scalar(value)
      end
    end

    def bastion_ssh_keys_payload(config)
      Array(config["digitalocean_keys"]).filter_map do |entry|
        next unless entry.is_a?(Hash)

        next unless entry["ref"].is_a?(String) && !entry["ref"].strip.empty?

        { "ref" => entry["ref"], "description" => entry["description"] }
      end
    end

    def bastion_authorized_keys_payload(config)
      Array(config["authorized_keys"]).filter_map do |entry|
        next unless entry.is_a?(Hash)
        next unless entry["key"].is_a?(String) && !entry["key"].strip.empty?

        {
          "key" => entry["key"],
          "description" => entry["description"]
        }
      end
    end

    def bastion_outbound_rules_hcl(config)
      rules = case config.fetch("egress_preset", "web")
      when "dns_only"
        egress_outbound_rules(["53"], protocols: %w[tcp udp])
      when "open"
        egress_outbound_rules(["1-65535"], protocols: %w[tcp udp]) +
          egress_outbound_rules([nil], protocols: ["icmp"])
      else
        egress_outbound_rules(["53"], protocols: %w[tcp udp]) +
          egress_outbound_rules(["80", "443"], protocols: ["tcp"]) +
          egress_outbound_rules(["123"], protocols: ["udp"])
      end
      hcl_list_of_objects(rules)
    end

    def egress_outbound_rules(ports, protocols:)
      ports.flat_map do |port|
        protocols.map do |protocol|
          {
            "protocol" => protocol,
            "port_range" => port,
            "destination_addresses" => ["0.0.0.0/0", "::/0"]
          }.compact
        end
      end
    end

    def cloudinit_authorized_keys(bootstrap)
      value = bootstrap["ssh_authorized_keys"]
      value.is_a?(Array) ? value : []
    end

    def cloud_init_user_data(bootstrap)
      raw_user_data = bootstrap["user_data"]
      document = if raw_user_data.nil? || raw_user_data.strip.empty?
        {}
      else
        YAML.safe_load(raw_user_data)
      end
      raise "bootstrap.user_data must contain a cloud-config YAML mapping" unless document.is_a?(Hash)

      users = Array(document["users"])
      users << {
        "name" => bootstrap.fetch("cloud_init_user", "opsd"),
        "groups" => ["sudo"],
        "shell" => "/bin/bash",
        "sudo" => "ALL=(ALL) NOPASSWD:ALL",
        "lock_passwd" => true,
        "ssh_authorized_keys" => cloudinit_authorized_keys(bootstrap)
      } unless users.any? { |user| user.is_a?(Hash) && user["name"] == bootstrap.fetch("cloud_init_user", "opsd") }
      document["users"] = users

      "#cloud-config\n#{YAML.dump(document).sub(/\A---\s*\n/, "")}"
    rescue Psych::Exception => e
      raise "bootstrap.user_data must contain valid cloud-config YAML: #{e.message}"
    end

    def capitalize(value)
      return value if value.nil? || value.empty?

      value[0].upcase + value[1..]
    end

    def family_droplet_scenario_id(manifest)
      topology = manifest.workload_topology
      database = manifest.primary_database
      cache = manifest.primary_cache
      database_enabled = !database.nil?
      engine = database&.fetch("engine", nil)
      cache_enabled = !cache.nil?

      case topology
      when "single"
        return "droplet-single-do-dns" unless database_enabled
        return "droplet-managed-postgres-valkey-do-dns" if database_enabled && engine == "postgres" && cache_enabled
        return "droplet-managed-postgres-do-dns" if engine == "postgres"
        return "droplet-managed-mysql-vpc-firewall-do-dns" if engine == "mysql" && manifest.composer_stack == "droplet-managed-mysql-vpc-firewall"
        return "droplet-managed-mysql-do-dns" if engine == "mysql"
      when "load-balanced"
        return "droplet-lb-managed-postgres-do-dns" if database_enabled && engine == "postgres"
        return "droplet-lb-managed-mysql-do-dns" if database_enabled && engine == "mysql"
        raise "Load-balanced droplet render currently requires a managed postgres or mysql database"
      end

      raise "Unsupported droplet topology/database combination"
    end

    def family_kubernetes_scenario_id(manifest)
      "kubernetes-foundation"
    end

    def default_tags(manifest, fallback_scenario)
      tags = manifest.dig("metadata", "tags")
      tags = tags.is_a?(Array) && !tags.empty? ? tags.dup : [manifest.environment, "managed-by-opsd"]
      tags << fallback_scenario unless tags.include?(fallback_scenario)
      tags
    end

    def default_project_description(manifest)
      "OPSd #{manifest.family} environment #{manifest.metadata_name}"
    end

    def default_project_purpose(manifest)
      "Service or API"
    end

    def normalize_droplet_image(image)
      image.to_s == "ubuntu-24-04" ? "ubuntu-24-04-x64" : image
    end

    def profile_value(value)
      value.to_s
    end

    def extra_nodes_payload(manifest)
      Array(manifest.nodes).filter_map do |node|
        next unless node.is_a?(Hash)

        {
          "id" => node["id"],
          "role" => node["role"],
          "size" => profile_value(node["profile"]),
          "image" => normalize_droplet_image(node["image"]),
          "reserved_ip" => node.dig("exposure", "reserved_ip") == true
        }
      end
    end

    def reserved_ip_enabled?(manifest)
      manifest.primary_compute_entry&.dig("exposure", "reserved_ip") == true
    end

    def dns_manage_zone?(manifest)
      dns = manifest.exposure_dns
      return false unless dns.is_a?(Hash) && dns["enabled"] == true

      dns.fetch("manage_zone", true) == true
    end

    def dns_domain_value(manifest)
      return nil if dns_manage_zone?(manifest)

      manifest.exposure_dns["domain"]
    end

    def composer_store
      @composer_store ||= ComposerStore.new(app_root: @app_root)
    end

    def provider_for(provider_name)
      @render_provider_catalog.provider(provider_name)
    end

    def array_value(value)
      value.is_a?(Array) ? value : []
    end

    def additional_dns_records_payload(dns)
      records = Array(dns.is_a?(Hash) ? dns["records"] : nil)
      records.each_with_index.each_with_object({}) do |(record, index), payload|
        next unless record.is_a?(Hash)

        payload["record_#{index + 1}"] = {
          "type" => record["type"],
          "name" => record["name"],
          "value" => record["value"],
          "target_ref" => record["target_ref"],
          "ttl" => record["ttl"],
          "priority" => record["priority"],
          "port" => record["port"],
          "weight" => record["weight"],
          "flags" => record["flags"],
          "tag" => record["tag"]
        }
      end
    end

    def load_balancer_forwarding_rules_payload(load_balancer, fallback_target_port:)
      rules = Array(load_balancer.is_a?(Hash) ? load_balancer["forwarding_rules"] : nil)
      if rules.any?
        return rules.filter_map { |rule| load_balancer_forwarding_rule_payload(rule) }
      end

      [
        load_balancer_forwarding_rule_payload(
          "entry_protocol" => load_balancer.is_a?(Hash) ? load_balancer.fetch("protocol", "http") : "http",
          "entry_port" => load_balancer.is_a?(Hash) ? load_balancer.fetch("port", 80) : 80,
          "target_protocol" => load_balancer.is_a?(Hash) ? load_balancer.fetch("target_protocol", "http") : "http",
          "target_port" => load_balancer.is_a?(Hash) ? load_balancer.fetch("target_port", fallback_target_port) : fallback_target_port
        )
      ]
    end

    def load_balancer_forwarding_rule_payload(rule)
      return nil unless rule.is_a?(Hash)

      {
        "entry_protocol" => rule["entry_protocol"],
        "entry_port" => rule["entry_port"],
        "target_protocol" => rule["target_protocol"],
        "target_port" => rule["target_port"]
      }
    end

    def load_balancer_tls_payload(load_balancer)
      certificate = load_balancer.is_a?(Hash) ? load_balancer.dig("tls", "certificate") : nil
      certificate = {} unless certificate.is_a?(Hash)
      {
        "mode" => certificate["mode"],
        "name" => certificate["name"],
        "domains" => Array(certificate["domains"])
      }
    end

    def public_ingress_ports_payload(manifest)
      exposure = manifest.primary_exposure_source
      ports = exposure.is_a?(Hash) ? exposure["ports"] : nil
      ports = Array(ports).filter_map { |port| port.is_a?(Integer) ? port : port.to_i } if ports.is_a?(Array)
      return ports if ports.is_a?(Array) && ports.any?

      workload_port = manifest.primary_compute_entry.is_a?(Hash) ? manifest.primary_compute_entry["port"] : nil
      Array(workload_port).filter_map { |port| port.is_a?(Integer) ? port : port.to_i }
    end

    def egress_outbound_rules_hcl(manifest, resource = nil)
      case security_egress_preset(manifest, resource)
      when "dns_only"
        <<~HCL.chomp
          [
            {
              protocol              = "tcp"
              port_range            = "53"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            },
            {
              protocol              = "udp"
              port_range            = "53"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            }
          ]
        HCL
      when "web"
        <<~HCL.chomp
          [
            {
              protocol              = "tcp"
              port_range            = "53"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            },
            {
              protocol              = "udp"
              port_range            = "53"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            },
            {
              protocol              = "tcp"
              port_range            = "80"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            },
            {
              protocol              = "tcp"
              port_range            = "443"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            },
            {
              protocol              = "udp"
              port_range            = "123"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            }
          ]
        HCL
      else
        <<~HCL.chomp
          [
            {
              protocol              = "tcp"
              port_range            = "1-65535"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            },
            {
              protocol              = "udp"
              port_range            = "1-65535"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            },
            {
              protocol              = "icmp"
              destination_addresses = toset(["0.0.0.0/0", "::/0"])
            }
          ]
        HCL
      end
    end

    def security_egress_preset(manifest, resource = nil)
      manifest.security_egress_for(resource).fetch("preset", "open").to_s
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end
  end
end
