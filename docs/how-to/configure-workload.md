# Connect your own container

Start with the [internal service example](../tutorials/application-patterns.md#internal-service).
Edit `environment.yaml` under `spec.layers.applications.components.web-app.values.workloads`.
Replace the sample image with a version your team can pull. Keep the workload
name stable when changing its image.

## Set ports, configuration and secrets

```yaml
web:
  namespace: default
  image:
    repository: registry.example.com/team/web
    tag: "1.2.0"
  imagePullSecrets: [registry-pull]
  containerPort: 3000
  servicePort: 8080
  replicaCount: 2
  probes:
    readiness: /ready
  env:
    LOG_LEVEL: info
    REGION:
      configMapKeyRef: {name: web-config, key: region}
    API_TOKEN:
      secretKeyRef: {name: web-auth, key: token}
```

Match the port and readiness path to your process. Create the pull Secret,
ConfigMap and application Secret in the workload namespace separately.
Keep secret values out of the manifest. Plain strings are copied into rendered
files. For a public service, start from the public pattern and retain its
`gateway: public` binding and HTTPS hostname. A Service alone is private.

## Attach storage

For an app that writes files, set `replicaCount: 1` and add a storage block
to that workload. Prepare the claim in its namespace before deployment.

```yaml
storage:
  existingClaim: web-files
  mountPath: /var/lib/web
```

The initial prerequisites file is a starting point. Update it yourself after
changing namespaces or claims. Keep persistent data outside automated pruning.

## Review an update or rollback

From the same workspace with the initial render in `preview/`, choose an unused
directory for each comparison.

```bash
opsd validate manifest environment.yaml
opsd render manifest environment.yaml --output next --include-platform
diff -u preview/main.tf next/main.tf
diff -u preview/layers/40-applications/workloads.yaml next/layers/40-applications/workloads.yaml
```

An image-only change should leave infrastructure and Service selectors intact.
To roll back, restore the previous image revision and render again. Check
database compatibility separately. A replica count is fixed. Cluster worker
autoscaling and workload autoscaling are separate decisions.
