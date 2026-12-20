# frozen_string_literal: true

module OPSd
  module DeploymentHelp
    # Keep the wizard and the standalone handoff on the same shell example.
    DIGITALOCEAN_PLAN = <<~'SHELL'.chomp
      (
        set +x
        [ -t 0 ] || exit 1
        printf 'DigitalOcean API token (hidden): ' >&2
        IFS= read -rs TF_VAR_digitalocean_token || exit 1
        printf '\n' >&2
        [ -n "$TF_VAR_digitalocean_token" ] || exit 1
        export TF_VAR_digitalocean_token
        tofu plan -input=false
      )
    SHELL
  end
end
