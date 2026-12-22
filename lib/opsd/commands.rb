# frozen_string_literal: true

module OPSd
  # The catalog describes syntax. Each adapter chooses its own visible subset.
  module Commands
    ALIASES = { "blueprints" => %w[list blueprints], "-v" => %w[version], "--version" => %w[version] }.freeze
    HELP = [
      [
        "Basics",
        [
          ["help", "Show help for commands"],
          ["version", "Print the CLI version"],
          ["completion", "Generate shell completion scripts or install a loader"],
          ["config", "Manage OPSd CLI context such as active provider"],
        ]
      ],
      [
        "Discovery",
        [
          ["list", "Browse blueprint catalog data discovered from workspace modules"],
          ["describe", "Show details for a specific blueprint"]
        ]
      ],
      [
        "Workflow",
        [
          ["init", "Start a project from a blueprint or application example"],
          ["validate", "Validate a manifest or Kubernetes module metadata"],
          ["verify", "Verify a manifest, plan or lifecycle snapshot against the OPSd contract"],
          ["modules", "Synchronize provider modules and Helm charts"],
          ["diff", "Compare local files with the last managed render"],
          ["render", "Render a manifest into a runnable OpenTofu stack"],
          ["bootstrap", "Confirm a Kubernetes context and install Argo CD"],
          ["export", "Package a rendered handoff into a portable exit pack"]
        ]
      ],
      [
        "Mutations",
        [
          ["add", "Add supported resources to an existing manifest"],
          ["resize", "Resize supported resources in an existing manifest"],
          ["scale", "Scale supported replicated resources"],
          ["attach", "Attach supported resources to each other"],
          ["detach", "Detach supported resources from each other"],
          ["remove", "Remove supported resources from an existing manifest"]
        ]
      ]
    ].freeze
    ROOTS = (HELP.flat_map { |_, rows| rows.map(&:first) } + ALIASES.keys.grep(/^[a-z]/)).freeze

    MANIFEST = { "name" => "manifest_path", "required" => true, "description" => "Path to a manifest file" }.freeze

    # Arguments are ordered. A nil flag denotes a positional argument.
    DEFINITIONS = {
      "bootstrap" => [
        ["--context", { "name" => "context", "required" => false, "description" => "Expected active Kubernetes context (required for automation)" }],
        ["--manifest", { "name" => "manifest_path", "required" => false, "description" => "Argo CD values and GitOps repository" }]
      ],
      "list blueprints" => [],
      "describe blueprint" => [
        [nil, { "name" => "blueprint", "required" => true, "description" => "Blueprint id to inspect" }],
        ["--variant", { "name" => "variant", "required" => false, "description" => "Optional blueprint variant" }]
      ],
      "validate manifest" => [
        [nil, MANIFEST],
        ["--platform", { "name" => "platform", "required" => false, "type" => "boolean", "default" => false, "description" => "Validate rendered infrastructure and Kubernetes platform (--platform)" }],
        ["--offline", { "name" => "offline", "required" => false, "type" => "boolean", "default" => false, "description" => "Use only prepared validation caches; requires platform=true (--offline)" }]
      ],
      "verify config" => [
        [nil, MANIFEST]
      ],
      "verify plan" => [
        [nil, { "name" => "plan_path", "required" => true, "description" => "Path to a plan JSON file" }]
      ],
      "verify lifecycle" => [
        [nil, { "name" => "snapshot_path", "required" => true, "description" => "Path to a lifecycle snapshot JSON file" }]
      ],
      "render manifest" => [
        [nil, MANIFEST],
        ["--output", { "name" => "output_dir", "required" => true, "description" => "Directory for rendered output" }],
        ["--include-platform", { "name" => "include_platform", "required" => false, "type" => "boolean", "default" => false, "description" => "Render platform from synchronized modules and cached charts without updating pins (--include-platform)" }]
      ],
      "export exit-pack" => [
        [nil, { "name" => "rendered_dir", "required" => true, "description" => "Rendered output directory" }],
        ["--output", { "name" => "output_path", "required" => true, "description" => "Exit-pack archive path" }]
      ],
      "modules sync" => [
        [nil, MANIFEST],
        ["--update", { "name" => "update", "required" => false, "type" => "boolean", "default" => false, "description" => "Explicitly resolve refs and update dependency pins (--update)" }]
      ],
      "add compute-group" => [
        [nil, MANIFEST],
        ["--id", { "name" => "id", "required" => true, "description" => "Compute group id" }],
        ["--role", { "name" => "role", "required" => true, "description" => "Compute group role" }],
        ["--type", { "name" => "type", "required" => true, "description" => "Compute type" }],
        ["--profile", { "name" => "profile", "required" => true, "description" => "Provider profile slug" }],
        ["--replicas", { "name" => "replicas", "required" => false, "type" => "integer", "default" => 1, "description" => "Replica count" }],
        ["--image", { "name" => "image", "required" => false, "description" => "Provider image identifier" }],
        ["--port", { "name" => "port", "required" => false, "type" => "integer", "description" => "Service port" }],
        ["--attach-to", { "name" => "attach_to", "required" => false, "type" => "array", "items" => { "type" => "string" }, "description" => "Load balancer ids (--attach-to per entry)" }],
        ["--link", { "name" => "links", "required" => false, "type" => "array", "items" => { "type" => "string" }, "description" => "Linked resource ids (--link per entry)" }]
      ],
      "add database" => [
        [nil, { "name" => "engine", "required" => true, "description" => "Database engine" }],
        [nil, MANIFEST],
        ["--id", { "name" => "id", "required" => false, "description" => "Database id" }]
      ],
      "add cache" => [
        [nil, { "name" => "engine", "required" => true, "description" => "Cache engine" }],
        [nil, MANIFEST],
        ["--id", { "name" => "id", "required" => false, "description" => "Cache id" }]
      ],
      "add node" => [
        [nil, { "name" => "type", "required" => true, "description" => "Node type" }],
        [nil, MANIFEST],
        ["--id", { "name" => "id", "required" => true, "description" => "Node id" }],
        ["--role", { "name" => "role", "required" => true, "description" => "Node role" }],
        ["--profile", { "name" => "profile", "required" => true, "description" => "Provider profile slug" }],
        ["--image", { "name" => "image", "required" => false, "description" => "Provider image identifier" }]
      ],
      "add object-storage" => [
        [nil, MANIFEST],
        ["--id", { "name" => "id", "required" => false, "description" => "Object storage id" }],
        ["--visibility", { "name" => "visibility", "required" => false, "description" => "Object storage visibility" }]
      ],
      "add load-balancer" => [
        [nil, MANIFEST],
        ["--id", { "name" => "id", "required" => true, "description" => "Load balancer id" }],
        ["--visibility", { "name" => "visibility", "required" => true, "description" => "Load balancer visibility" }],
        ["--protocol", { "name" => "protocol", "required" => false, "description" => "Listener protocol" }],
        ["--port", { "name" => "port", "type" => "integer", "required" => true, "description" => "Listener port" }],
        ["--target-port", { "name" => "target_port", "type" => "integer", "required" => true, "description" => "Target port" }]
      ],
      "add cdn-endpoint" => [
        [nil, MANIFEST],
        ["--origin", { "name" => "origin", "required" => true, "description" => "Origin object storage id" }],
        ["--id", { "name" => "id", "required" => false, "description" => "CDN endpoint id" }],
        ["--visibility", { "name" => "visibility", "required" => false, "description" => "Endpoint visibility" }],
        ["--domain", { "name" => "domain", "required" => false, "description" => "DNS domain" }],
        ["--record", { "name" => "record", "required" => false, "description" => "DNS record name" }]
      ],
      "resize compute-group" => [
        [nil, MANIFEST],
        [nil, { "name" => "resource_id", "required" => true, "description" => "Compute group id" }],
        ["--profile", { "name" => "profile", "required" => true, "description" => "Provider profile slug" }]
      ],
      "scale compute-group" => [
        [nil, MANIFEST],
        [nil, { "name" => "resource_id", "required" => true, "description" => "Compute group id" }],
        ["--replicas", { "name" => "replicas", "required" => true, "description" => "Replica count" }]
      ],
      "attach compute-group" => [
        [nil, MANIFEST],
        [nil, { "name" => "resource_id", "required" => true, "description" => "Compute group id" }],
        ["--to", { "name" => "load_balancer_id", "required" => true, "description" => "Load balancer id" }]
      ],
      "detach compute-group" => [
        [nil, MANIFEST],
        [nil, { "name" => "resource_id", "required" => true, "description" => "Compute group id" }],
        ["--from", { "name" => "load_balancer_id", "required" => true, "description" => "Load balancer id" }]
      ],
      "remove" => [
        [nil, { "name" => "resource", "required" => true, "description" => "Resource kind" }],
        [nil, MANIFEST],
        [nil, { "name" => "resource_id", "required" => true, "description" => "Resource id" }]
      ],
      "validate module" => [[nil, { "name" => "module_path", "required" => true, "description" => "Module metadata file" }]],
      "diff" => [
        [nil, { "name" => "directory", "required" => true, "description" => "Rendered output directory" }],
        ["--manifest", { "name" => "manifest_path", "required" => false, "description" => "Compare source manifest and lock" }]
      ]
    }.freeze

    module_function

    def subjects(command)
      DEFINITIONS.keys.filter_map do |path|
        root, subject = path.split
        subject if root == command
      end
    end

    def flags(path)
      DEFINITIONS.fetch(path).filter_map(&:first)
    end

    def option_help(path)
      DEFINITIONS.fetch(path).filter_map do |flag, argument|
        next unless flag

        label = argument["type"] == "boolean" ? flag : "#{flag} <#{argument.fetch('name')}>"
        [label, argument.fetch("description").delete_suffix(" (#{flag})")]
      end
    end

    def argv(path, parameters)
      values = parameters.transform_keys(&:to_s)
      args = path.split
      DEFINITIONS.fetch(path).each do |flag, argument|
        key = argument.fetch("name")
        next unless argument.fetch("required") || values.key?(key)

        value = values.fetch(key)
        case argument["type"]
        when "boolean"
          args << flag if value == true
        when "array"
          Array(value).each { |item| args.push(flag, item.to_s) }
        else
          next if !argument["required"] && value.to_s.empty?

          args << flag if flag
          args << value.to_s
        end
      end
      args
    end
  end
end
