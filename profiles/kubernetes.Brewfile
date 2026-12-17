brew "kubernetes-cli" # Kubernetes control-plane client (kubectl) for interactive host use.
brew "helm"    # Kubernetes package and release manager for interactive host use.
brew "k9s"     # Terminal UI for interactive Kubernetes operations.
brew "kubectx" # Fast Kubernetes context and namespace switching.
brew "stern"   # Concurrent host-side log tailing across Kubernetes pods.
# Two local-cluster tools, a deliberate exception to one-tool-per-job: they answer
# different questions. k3d runs k3s (Traefik, ServiceLB, metrics-server included),
# the daily driver. kind runs upstream Kubernetes, the parity tool for a project
# whose production target is EKS, GKE or AKS. Choose by production target.
brew "k3d"         # Runs k3s clusters in containers on the selected runtime.
brew "kind"        # Runs upstream Kubernetes clusters, for managed-cloud parity.
# The inner loop against those clusters (ADR-029, after setup-dev-mac ADR-062). On the
# Linux host, not in a container: it watches the project tree and drives docker and
# kubectl, so a container would need the Docker socket, the kubeconfig and a source
# mount. Its web UI binds localhost by default. Nothing else here does the job:
# `docker compose watch` stops at Compose, and Skaffold, DevSpace and Garden are absent.
brew "tilt"        # Rebuilds and redeploys a project to a local cluster on each file change.
brew "kubeconform" # Validates manifests against Kubernetes schemas without cluster access.
brew "krew"        # Plugin manager for kubectl.
# GitOps and manifest handling for remote clusters. All single static binaries.
brew "argocd"    # CLI for Argo CD: app sync, diff and rollback against remote clusters.
brew "kustomize" # Standalone overlay rendering, for pipelines that cannot rely on kubectl -k.
brew "helmfile"  # Declares and reconciles many Helm releases as one desired state.
brew "kubeseal"  # Encrypts secrets to SealedSecrets so manifests are safe to commit.
# Cilium: management and network observability.
brew "cilium-cli"  # Cilium CNI management.
brew "hubble"      # Cilium network observability CLI.
