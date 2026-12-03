# Multi-Cloud Kubernetes Demo

A demo of a **single Kubernetes cluster spanning [KodeBox](https://kodekloud.com/), AWS, Azure, and Google Cloud**.

The project explores how Kubernetes can manage workloads across multiple cloud providers, control workload placement, and recover application replicas when a worker node becomes unavailable.

![](./assets/diagram.png)

## Video Demo

<iframe width="640" height="360" src="https://www.youtube.com/embed/v0cfHvBvWrc?si=m_F38hR_QCJi0Qmr" title="Demo" frameborder="0" allowfullscreen referrerpolicy="strict-origin-when-cross-origin"></iframe>

The video covers the architecture, cluster setup, cross-cloud application deployment, workload placement, and worker failure-recovery demonstration.

## Architecture

- **Control plane:** K3s server running on a Linux VM hosted on [KodeBox](https://kodekloud.com/).
- **Worker nodes:** One Linux VM each in AWS, Azure, and Google Cloud, joined to the same cluster using [K3s agents](https://docs.k3s.io/cli/agent).
- **Networking:** Flannel with the `wireguard-native` backend for encrypted cross-node communication.
- **Infrastructure:** Terraform configuration for provisioning the AWS, Azure, and GCP worker environments.
- **Application:** A Node.js application containerized with Docker and deployed to Kubernetes.

All four machines belong to one cluster and are managed through a single Kubernetes API and `kubectl` context.

## What the Demo Covers

1. **Cluster setup:** Verify that the KodeBox control plane and all three cloud workers are part of one Kubernetes cluster.
2. **Cross-cloud application:** Deploy the application and observe which pod and cloud handle incoming requests.
3. **Workload placement:** Use Kubernetes node labels and scheduling rules to control which worker nodes are eligible to run the application.
4. **Failure recovery:** Stop a worker VM and observe Kubernetes replace the affected application pod on the remaining workers.

The failure test demonstrated recovery from an individual worker VM failure while the control plane remained available. The observed recovery time was approximately **57 seconds** (watch the [demo](#video-demo) to learn more).

## Application

The application exposes the following endpoints:

| Endpoint | Purpose |
|---|---|
| `/` | Application information |
| `/api/info` | Returns details about the pod handling the request |
| `/healthz` | Liveness probe |
| `/readyz` | Readiness probe |

The `/api/info` endpoint returns the pod name, pod IP, Kubernetes node, cloud provider, request ID, and timestamp.

```bash
kubectl logs test-client | jq -R 'fromjson? // .'
```

Example response:

```json
{
  "status": "ok",
  "request_id": "unique-request-id",
  "timestamp": "2026-11-30T12:00:00.000Z",
  "application": "multi-cloud-demo",
  "instance": {
    "pod": "multi-cloud-demo-xxxxx",
    "pod_ip": "10.42.x.x",
    "node": "aws-worker",
    "cloud": "aws"
  }
}
```

The Kubernetes Deployment runs seven replicas and uses node labels, topology spread constraints, and custom tolerations to control placement and handle worker failures.

## Scheduling and Workload Placement

The Deployment uses Kubernetes scheduling features to control which nodes can run the application and encourage replicas to spread across cloud providers.

### 1. Control node eligibility

We use a `nodeSelector` to schedule the application only on nodes labelled `app-placement=active`.

```yaml
nodeSelector:
  app-placement: "active"
```

This lets us control workload eligibility by adding or removing a label from a worker node, without modifying the Deployment.

We keep this separate from the `cloud` label, which identifies the cloud provider each node belongs to.

### 2. Influence distribution across clouds

We use a [topology spread constraint](https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/) to encourage replicas to spread across different cloud providers.

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: cloud
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        app: multi-cloud-demo
```

With seven replicas and three eligible cloud domains, this encourages Kubernetes to place distributed replicas accordingly.

`ScheduleAnyway` makes this a soft scheduling preference rather than a hard requirement. Kubernetes can still schedule workloads when an even distribution isn't possible.

### 3. Change workload placement using labels

For example, to make the AWS worker ineligible to run the application:

```bash
kubectl label node aws-worker app-placement-
```

The existing pods are not automatically moved when a node label changes. To demonstrate the new scheduling rules, we recreate the application pods:

```bash
kubectl delete pods -l app=multi-cloud-demo
```

The Deployment creates replacement pods, and the scheduler places them on the remaining eligible workers.

To restore AWS scheduling eligibility:

```bash
kubectl label node aws-worker app-placement=active --overwrite
```

### 4. Handle worker failures

The Deployment also includes 30-second tolerations for unavailable nodes:

```yaml
tolerations:
  - key: "node.kubernetes.io/not-ready"
    operator: "Exists"
    effect: "NoExecute"
    tolerationSeconds: 30

  - key: "node.kubernetes.io/unreachable"
    operator: "Exists"
    effect: "NoExecute"
    tolerationSeconds: 30
```

These control how long a pod tolerates the relevant node taints before eviction. They do not control failure detection itself. Once the unavailable pod is evicted, the Deployment controller creates a replacement on an eligible, healthy worker.

Together, these settings let us control workload eligibility, encourage cross-cloud distribution, and support recovery when a worker fails.

## Provisioning the Infrastructure

The `terraform-infra/` directory contains the Terraform configuration and scripts to provision the worker infrastructure across AWS, Azure, and Google Cloud.

### 1. Configure Cloud Credentials

Copy the example credentials file and add your cloud provider credentials:

```
cd terraform-infra
cp creds.sh.example creds.sh
```

Edit `creds.sh` and provide the required AWS, Azure, and GCP configuration values.

**Important:** `creds.sh` contains sensitive credentials and is gitignored. Do not commit this file.

### 2. Load the Credentials

Source the credentials and azure login details into your current shell session:

```
source ./scripts/creds.sh
source ./scripts/azure-login.sh
```

### 3. Authenticate with Google Cloud

Terraform uses Google Cloud Application Default Credentials (ADC) to authenticate with GCP.

Run:

```
gcloud auth application-default login
```

Complete the authentication flow in your browser to make sure you are signed into the correct account.

### 4. Provision the Infrastructure

Once the credentials are configured and authentication is complete, run:

```
./scripts/start.sh
```

This starts the Terraform provisioning workflow for the cloud infrastructure.

### 5. Destroy the Infrastructure

When you're finished with the demo, you can tear down the provisioned resources using:

```
./scripts/del.sh
```

**Note:** Review the Terraform plan and ensure you are targeting the intended resources before provisioning or destroying infrastructure.

## Running the Application

### Prerequisites

- Docker
- `kubectl` configured to access the cluster
- A running K3s cluster with the required worker nodes joined
- Access to a container image registry

### 1. Build and Push the Image

From the repository root:

```bash
docker build -t vkunal/multi-cloud-demo:1.1 ./app
docker push vkunal/multi-cloud-demo:1.1
```

If you use a different image registry or tag, update the image reference in the Kubernetes Deployment manifest.

### 2. Verify the Cluster

```bash
kubectl get nodes -o wide
kubectl get nodes -L cloud,app-placement
```

The cluster should contain the KodeBox control-plane node and workers labelled `cloud=aws`, `cloud=azure`, and `cloud=gcp`.

All three workers should have the `app-placement=active` label.

### 3. Deploy the Application

Apply the Kubernetes manifests:

```bash
kubectl apply -f app/kubernetes/
```

Check the Deployment, pods, and Service:

```bash
kubectl get deployments
kubectl get pods -o wide
kubectl get services
```

### 4. Access the Application

Forward the Kubernetes Service to your local machine:

```bash
kubectl port-forward svc/multi-cloud-demo 8080:80
```

The application is now accessible at:

- [http://localhost:8080](http://localhost:8080)
- [http://localhost:8080/api/info](http://localhost:8080/api/info)

## Infrastructure and Setup Notes

The `terraform-infra/` directory contains the Terraform configuration for provisioning the worker infrastructure across AWS, Azure, and GCP.

The KodeBox control-plane environment, K3s installation, worker joining, and Kubernetes workload deployment are handled separately.

For more details:

- [`assets/files/final-testing.md`](assets/files/final-testing.md) - Final testing procedure and validation.
- [`assets/files/issues.md`](assets/files/issues.md) - Issues encountered during infrastructure and cluster setup.
- [`assets/files/notes.md`](assets/files/notes.md) - Infrastructure and configuration notes.

## Important Considerations

- This is a **single-control-plane demonstration**, not a highly available Kubernetes control-plane setup.
- Workload recovery depends on available capacity and connectivity across the surviving workers.
- The failure test covers an individual worker VM becoming unavailable, not an entire cloud-provider outage.
- Topology spreading with `ScheduleAnyway` encourages distribution but does not guarantee perfectly even placement.
- Running one cluster across multiple clouds introduces networking, latency, and operational trade-offs.