# Final Testing and Validation

This document covers the final testing phase of the multi-cloud Kubernetes demonstration.

The objective is to validate that a single K3s cluster, with its control plane hosted on KodeBox and worker nodes distributed across AWS, Azure and GCP, can:

1. Deploy application replicas across multiple cloud providers.
2. Route application requests to pods running on different clouds.
3. Control workload placement using Kubernetes node labels.
4. Recover application replicas when an actual worker VM becomes unavailable.
5. Measure the time taken by Kubernetes to detect the failure and restore the application to its desired replica count.

The tests use a simplified workload-placement approach based on node labels instead of modifying the Deployment with node affinity rules.

---

# 1. Verify Cluster Health

**Objective:** Confirm that the K3s cluster is healthy and all worker nodes across the three cloud providers are connected to the control plane.

Run:

```bash
kubectl get nodes -L cloud,app-placement -o wide
```

**Expected result:**

- `kodebox-control-plane` is Ready.
- `aws-worker` is Ready and labelled `cloud=aws`.
- `azure-worker` is Ready and labelled `cloud=azure`.
- `gcp-worker` is Ready and labelled `cloud=gcp`.
- All three worker nodes have the `app-placement=active` label.
- The control-plane node does not need the `app-placement=active` label.

If the worker labels are missing, apply them:

```bash
kubectl label node aws-worker cloud=aws --overwrite
kubectl label node azure-worker cloud=azure --overwrite
kubectl label node gcp-worker cloud=gcp --overwrite
```

Enable all three workers for application scheduling:

```bash
kubectl label node aws-worker app-placement=active --overwrite
kubectl label node azure-worker app-placement=active --overwrite
kubectl label node gcp-worker app-placement=active --overwrite
```

Verify the labels:

```bash
kubectl get nodes -L cloud,app-placement
```

**What this verifies:**

- The control plane can communicate with all three cloud-hosted worker nodes.
- Each worker has an accurate cloud identity.
- All three workers are eligible to run the application.

**Important distinction:**

- `cloud` identifies the cloud provider and is used for topology spreading.
- `app-placement` controls whether a node is eligible to run this application.

These labels serve different purposes and should not be interchanged.

---

# 2. Deploy the Multi-Cloud Application

**Objective:** Deploy three application replicas with scheduling rules that allow Kubernetes to distribute them across the three cloud providers.

The Deployment uses:

- Three replicas.
- A `nodeSelector` targeting nodes labelled `app-placement=active`.
- A topology spread constraint using the `cloud` node label.
- A soft topology-spreading policy using `ScheduleAnyway`.
- Two custom tolerations of 30 seconds for node unavailability.

## Deployment and Service manifest

Apply the following configuration:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: multi-cloud-demo
spec:
  replicas: 3
  selector:
    matchLabels:
      app: multi-cloud-demo
  template:
    metadata:
      labels:
        app: multi-cloud-demo
    spec:
      nodeSelector:
        app-placement: "active"

      # Reduce the time pods tolerate an unavailable node
      tolerations:
        - key: "node.kubernetes.io/not-ready"
          operator: "Exists"
          effect: "NoExecute"
          tolerationSeconds: 30

        - key: "node.kubernetes.io/unreachable"
          operator: "Exists"
          effect: "NoExecute"
          tolerationSeconds: 30

      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: cloud
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels:
              app: multi-cloud-demo

      containers:
        - name: multi-cloud-demo
          image: vkunal/multi-cloud-demo:1.1
          imagePullPolicy: Always

          ports:
            - name: http
              containerPort: 3000
              protocol: TCP

          env:
            - name: POD_NAME
              valueFrom:
                fieldRef:
                  fieldPath: metadata.name

            - name: POD_IP
              valueFrom:
                fieldRef:
                  fieldPath: status.podIP

            - name: NODE_NAME
              valueFrom:
                fieldRef:
                  fieldPath: spec.nodeName

          readinessProbe:
            httpGet:
              path: /readyz
              port: http
            initialDelaySeconds: 3
            periodSeconds: 5

          livenessProbe:
            httpGet:
              path: /healthz
              port: http
            initialDelaySeconds: 10
            periodSeconds: 10

          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 250m
              memory: 128Mi
---
apiVersion: v1
kind: Service
metadata:
  name: multi-cloud-demo
spec:
  type: ClusterIP
  selector:
    app: multi-cloud-demo
  ports:
    - name: http
      port: 80
      targetPort: http
      protocol: TCP
```

Save the configuration as `multi-cloud-demo.yaml`.

Apply it:

```bash
kubectl apply -f multi-cloud-demo.yaml
```

Verify the Deployment:

```bash
kubectl get deployment multi-cloud-demo
```

Verify the pods:

```bash
kubectl get pods -l app=multi-cloud-demo -o wide
```

Verify the Service:

```bash
kubectl get svc multi-cloud-demo
```

## Verify the custom tolerations

Inspect the Deployment:

```bash
kubectl get deployment multi-cloud-demo -o yaml
```

Inspect an actual application pod:

```bash
kubectl get pod <pod-name> -o json | jq '.spec.tolerations'
```

**Expected result:**

The application pods should contain both:

- `node.kubernetes.io/not-ready` with `tolerationSeconds: 30`.
- `node.kubernetes.io/unreachable` with `tolerationSeconds: 30`.

**What this verifies:**

The Deployment is configured with the intended scheduling rules and shorter pod toleration periods for the upcoming failure-recovery experiment.

**Important:** The 30-second toleration applies after the relevant node taint is applied. It does not mean Kubernetes detects a failed VM in 30 seconds.

---

# 3. Verify Application Distribution Across All Three Clouds

**Objective:** Confirm that Kubernetes can schedule application replicas across AWS, Azure and GCP.

The application Deployment uses:

```yaml
nodeSelector:
  app-placement: "active"
```

This makes all nodes carrying the `app-placement=active` label eligible for scheduling.

The topology spread constraint uses:

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: cloud
    whenUnsatisfiable: ScheduleAnyway
```

This encourages Kubernetes to distribute replicas evenly across the different cloud domains.

Inspect the running pods:

```bash
kubectl get pods -l app=multi-cloud-demo -o wide
```

For a more explicit view:

```bash
kubectl get pods -l app=multi-cloud-demo \
  -o custom-columns="POD:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase"
```

**Expected initial placement:**

| Replica | Worker node | Cloud |
|---|---|---|
| Pod 1 | aws-worker | AWS |
| Pod 2 | azure-worker | Azure |
| Pod 3 | gcp-worker | GCP |

The intended initial distribution is one replica per cloud.

**What this verifies:**

- Kubernetes can schedule application workloads across three different cloud providers.
- The `app-placement` node selector identifies eligible worker nodes.
- The topology spread constraint encourages an even distribution across cloud domains.

**Important:** `ScheduleAnyway` is a soft scheduling preference, not a guarantee. Verify the actual placement before proceeding.

---

# 4. Test Service-Level Traffic Distribution

**Objective:** Verify that the Kubernetes Service can route requests to application pods running on different cloud providers.

The application exposes the following endpoints:

| Endpoint | Purpose |
|---|---|
| `/` | Application information |
| `/api/info` | Returns information about the pod handling the request |
| `/healthz` | Liveness probe |
| `/readyz` | Readiness probe |

The `/api/info` endpoint returns:

- Pod name
- Pod IP
- Kubernetes node name
- Cloud provider
- Request ID
- Timestamp

Create a temporary test client inside the cluster:

```bash
kubectl run test-client \
  --image=curlimages/curl:latest \
  --restart=Never \
  --command -- sh -c '
    end=$(( $(date +%s) + 300 ))
    while [ $(date +%s) -lt $end ]; do
      curl -s --max-time 5 http://multi-cloud-demo/api/info
      echo
      sleep 10
    done
  '
```

Inspect the output:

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

During the test, verify that requests are handled by application pods running across AWS, Azure and GCP.

**What this verifies:**

- The Kubernetes Service can reach application pods across cloud providers.
- Cross-cloud pod networking is functional.
- Requests can be routed to different replicas without directly addressing individual pods.

**Important:** Kubernetes Service routing does not guarantee perfectly even or round-robin distribution. The objective is to verify that requests can reach replicas across the cloud providers.

Clean up the temporary test client:

```bash
kubectl delete pod test-client
```

---

# 5. Test Custom Workload Placement Using Node Labels

**Objective:** Demonstrate that application replicas can be restricted to selected cloud providers by changing node labels, without modifying the Deployment configuration.

This is the simplified workload-placement approach used in the final implementation.

The Deployment continues to use:

```yaml
nodeSelector:
  app-placement: "active"
```

Instead of changing the Deployment with node affinity rules, we control scheduling eligibility by adding or removing the `app-placement=active` label from worker nodes.

The `cloud` labels remain unchanged because they represent the actual cloud provider.

## Scenario A: Restrict the application to Azure and GCP

Remove the workload-placement label from AWS:

```bash
kubectl label node aws-worker app-placement-
```

Verify the node labels:

```bash
kubectl get nodes -L cloud,app-placement
```

At this point:

| Worker | Cloud label | Workload eligible? |
|---|---|---|
| aws-worker | aws | No |
| azure-worker | azure | Yes |
| gcp-worker | gcp | Yes |

**Important:** Changing a node label does not automatically evict existing pods from that node.

To demonstrate the new scheduling eligibility, recreate the application pods:

```bash
kubectl delete pods -l app=multi-cloud-demo
```

Wait for the Deployment to recreate them:

```bash
kubectl get pods -l app=multi-cloud-demo -o wide -w
```

Once all three replicas are Ready, inspect their placement:

```bash
kubectl get pods -l app=multi-cloud-demo -o wide
```

**Expected result:**

- No application pods on AWS.
- Application replicas scheduled on Azure and GCP.
- The replicas should preferably be distributed 2+1 across the two eligible clouds.

The exact distribution should be verified rather than assumed.

## Scenario B: Demonstrate placement on a single cloud

To restrict the application to Azure only, remove the workload-placement label from GCP:

```bash
kubectl label node gcp-worker app-placement-
```

AWS already has the label removed.

Verify:

```bash
kubectl get nodes -L cloud,app-placement
```

Recreate the application pods:

```bash
kubectl delete pods -l app=multi-cloud-demo
```

Observe scheduling:

```bash
kubectl get pods -l app=multi-cloud-demo -o wide -w
```

**Expected result:**

All three application replicas should be scheduled on `azure-worker`, assuming sufficient resources.

This demonstrates that the workload can be restricted to a specific cloud provider through node-label changes alone.

## Scenario C: Restore scheduling eligibility across all three clouds

Before the failure-recovery experiment, restore the workload-placement label on all workers:

```bash
kubectl label node aws-worker app-placement=active --overwrite
kubectl label node azure-worker app-placement=active --overwrite
kubectl label node gcp-worker app-placement=active --overwrite
```

Verify:

```bash
kubectl get nodes -L cloud,app-placement
```

Recreate the application pods to establish the intended initial distribution:

```bash
kubectl delete pods -l app=multi-cloud-demo
```

Wait for all three replicas to become Ready:

```bash
kubectl get pods -l app=multi-cloud-demo -o wide -w
```

**What this demonstrates:**

- Workload placement can be controlled through node labels.
- The Deployment does not need to be patched for every placement change.
- Cloud identity and workload eligibility are maintained as separate concepts.

**Important:** Do not change the `cloud` labels to move workloads. Only change `app-placement`.

---

# 6. Prepare for Actual Worker VM Failure and Recovery

**Objective:** Validate that Kubernetes can detect an actual worker VM failure and recreate its application replica on one of the remaining cloud providers.

This test replaces the earlier cordon-and-delete simulation with a real VM shutdown.

We will use Azure as the initial failure target.

## Step 1: Restore the initial cluster configuration

Ensure all three workers are labelled:

```bash
kubectl get nodes -L cloud,app-placement -o wide
```

All three should have:

```text
app-placement=active
```

Ensure the Deployment does not contain any old node affinity restrictions:

```bash
kubectl get deployment multi-cloud-demo -o yaml
```

The intended Deployment should use the `app-placement` node selector and should not contain the earlier Azure/GCP-only node affinity rule.

## Step 2: Verify initial application placement

```bash
kubectl get pods -l app=multi-cloud-demo -o wide
```

Before proceeding, confirm:

- Three replicas are Running and Ready.
- One replica is running on `aws-worker`.
- One replica is running on `azure-worker`.
- One replica is running on `gcp-worker`.

If the distribution is not correct, resolve it before starting the experiment.

## Step 3: Understand the expected failure behaviour

When the Azure VM is stopped:

1. The K3s agent on Azure stops communicating with the control plane.
2. Kubernetes eventually marks the Azure node `NotReady` or `Unknown`.
3. The node controller applies an appropriate taint, such as `node.kubernetes.io/unreachable`.
4. The application's 30-second toleration period begins once the relevant taint is applied.
5. Kubernetes evicts the unavailable application pod.
6. The Deployment controller creates a replacement pod.
7. The scheduler places the replacement on an eligible surviving worker, AWS or GCP.
8. The replacement pod starts and passes its readiness probe.
9. The Deployment returns to three Ready replicas.

**Important distinction:**

The 30-second toleration does not control failure detection. It controls how long the pod tolerates the relevant taint.

Total recovery time also includes node failure detection, pod eviction, scheduling, container startup and readiness checks.

---

# 7. Monitor and Measure Application Recovery

**Objective:** Record the recovery timeline and calculate how long Kubernetes takes to restore the desired replica count after the VM shutdown.

We will run a monitoring script directly on the KodeBox control-plane machine.

The script observes Kubernetes state using `kubectl`, records timestamps and writes the results to a log file.

It does not stop VMs, delete pods or modify the cluster.

## Step 1: Check monitoring prerequisites

The control-plane environment should have:

- `kubectl`
- `jq`
- Access to the K3s cluster

Verify:

```bash
kubectl get nodes
jq --version
```

## Step 2: Create the monitoring script

Create the file:

```bash
nano monitor-recovery.sh
```

Paste the monitoring script below:

```bash
#!/usr/bin/env bash

set -Eeuo pipefail

# --------------------------------------------------
# Configuration
# --------------------------------------------------

FAILED_NODE="${1:-}"

NAMESPACE="default"
DEPLOYMENT="multi-cloud-demo"
SELECTOR="app=multi-cloud-demo"

POLL_INTERVAL=2
TIMEOUT_SECONDS=900

LOG_FILE="recovery-$(date -u +%Y%m%dT%H%M%SZ).log"

# --------------------------------------------------
# Logging helpers
# --------------------------------------------------

exec > >(tee -a "$LOG_FILE") 2>&1

log() {
    printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

elapsed() {
    echo "$(( $(date +%s) - START_EPOCH ))"
}

mark() {
    log "$1 | Elapsed: $(elapsed)s"
}

# --------------------------------------------------
# Pre-flight checks
# --------------------------------------------------

if [[ -z "$FAILED_NODE" ]]; then
    echo "Usage: $0 <failed-node-name>"
    echo "Example: $0 azure-worker"
    exit 1
fi

for cmd in kubectl jq; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: Required command '$cmd' is not installed."
        exit 1
    fi
done

if ! kubectl get node "$FAILED_NODE" >/dev/null 2>&1; then
    echo "ERROR: Node '$FAILED_NODE' not found."
    exit 1
fi

log "=============================================="
log "MULTI-CLOUD APPLICATION RECOVERY MONITOR"
log "=============================================="

log "Target node: $FAILED_NODE"
log "Deployment: $DEPLOYMENT"
log "Namespace: $NAMESPACE"
log "Polling interval: ${POLL_INTERVAL}s"

# --------------------------------------------------
# Capture initial state
# --------------------------------------------------

log "Checking initial cluster state..."

NODE_STATUS=$(
    kubectl get node "$FAILED_NODE" -o json |
    jq -r '[.status.conditions[] | select(.type == "Ready") | .status][0] // "Unknown"'
)

if [[ "$NODE_STATUS" != "True" ]]; then
    log "ERROR: Target node is not Ready."
    exit 1
fi

DEPLOYMENT_JSON=$(kubectl get deployment "$DEPLOYMENT" \
    -n "$NAMESPACE" -o json)

DESIRED_REPLICAS=$(jq -r '.spec.replicas // 1' <<< "$DEPLOYMENT_JSON")

BASELINE_JSON=$(kubectl get pods \
    -n "$NAMESPACE" \
    -l "$SELECTOR" \
    -o json)

BASELINE_NAMES=$(jq -c '[.items[].metadata.name]' <<< "$BASELINE_JSON")

FAILED_PODS=$(jq -c --arg node "$FAILED_NODE" \
    '[.items[] | select(.spec.nodeName == $node) | .metadata.name]' \
    <<< "$BASELINE_JSON")

FAILED_POD_COUNT=$(jq 'length' <<< "$FAILED_PODS")

if [[ "$FAILED_POD_COUNT" -ne 1 ]]; then
    log "ERROR: Expected exactly one application pod on $FAILED_NODE."
    log "Found $FAILED_POD_COUNT."
    exit 1
fi

FAILED_POD=$(jq -r '.[0]' <<< "$FAILED_PODS")

INITIAL_READY=$(jq \
    '[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))] | length' \
    <<< "$BASELINE_JSON")

if [[ "$INITIAL_READY" -ne "$DESIRED_REPLICAS" ]]; then
    log "ERROR: Not all desired replicas are Ready."
    log "Ready: $INITIAL_READY / $DESIRED_REPLICAS"
    exit 1
fi

log "Initial state captured."
log "Target pod: $FAILED_POD"
log "Ready replicas: $INITIAL_READY / $DESIRED_REPLICAS"

log "Initial pod placement:"
kubectl get pods -n "$NAMESPACE" -l "$SELECTOR" -o wide

# --------------------------------------------------
# Start experiment
# --------------------------------------------------

echo
log "Monitoring is ready."
log "STOP THE VM '$FAILED_NODE' from your cloud console."
log "After initiating the shutdown, return here and press ENTER."
echo

read -r -p "Press ENTER after initiating VM shutdown..."

START_EPOCH=$(date +%s)
START_TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ)

mark "T0 - VM shutdown initiated (operator marker)"

# --------------------------------------------------
# Recovery tracking
# --------------------------------------------------

NODE_FAILED=false
OLD_POD_REMOVED=false
REPLACEMENT_SCHEDULED=false
RECOVERY_COMPLETE=false

REPLACEMENT_POD=""
REPLACEMENT_NODE=""

LAST_HEARTBEAT=$START_EPOCH

log "Beginning Kubernetes recovery monitoring..."

while true; do

    NOW=$(date +%s)
    DURATION=$((NOW - START_EPOCH))

    if (( DURATION >= TIMEOUT_SECONDS )); then
        log "TIMEOUT: Recovery not completed within ${TIMEOUT_SECONDS}s."
        break
    fi

    # 1. Monitor node health

    CURRENT_NODE_STATUS=$(
        kubectl get node "$FAILED_NODE" -o json 2>/dev/null |
        jq -r '[.status.conditions[] | select(.type == "Ready") | .status][0] // "Unknown"' \
        || echo "Unknown"
    )

    if [[ "$CURRENT_NODE_STATUS" != "True" && "$NODE_FAILED" == false ]]; then
        NODE_FAILED=true
        mark "T1 - Node became $CURRENT_NODE_STATUS"
    fi

    # 2. Get current application pods

    CURRENT_PODS=$(kubectl get pods \
        -n "$NAMESPACE" \
        -l "$SELECTOR" \
        -o json)

    # 3. Detect original pod removal

    OLD_POD_EXISTS=$(jq -r --arg pod "$FAILED_POD" \
        'any(.items[]; .metadata.name == $pod)' \
        <<< "$CURRENT_PODS")

    if [[ "$OLD_POD_EXISTS" == false && "$OLD_POD_REMOVED" == false ]]; then
        OLD_POD_REMOVED=true
        mark "T2 - Original pod removed from Kubernetes API"
    fi

    # 4. Detect replacement scheduling

    if [[ "$REPLACEMENT_SCHEDULED" == false ]]; then

        REPLACEMENT=$(
            jq -r \
                --arg failed "$FAILED_NODE" \
                --argjson baseline "$BASELINE_NAMES" \
                '
                [
                  .items[]
                  | select((.spec.nodeName // "") != "")
                  | select(.spec.nodeName != $failed)
                  | select(
                      .metadata.name as $name
                      | ($baseline | index($name)) == null
                    )
                ]
                | first // empty
                | [
                    .metadata.name,
                    .spec.nodeName
                  ]
                | @tsv
                ' <<< "$CURRENT_PODS"
        )

        if [[ -n "$REPLACEMENT" ]]; then
            IFS=$'\t' read -r REPLACEMENT_POD REPLACEMENT_NODE <<< "$REPLACEMENT"

            REPLACEMENT_SCHEDULED=true

            mark "T3 - Replacement scheduled on surviving node"
            log "Replacement pod: $REPLACEMENT_POD"
            log "Replacement node: $REPLACEMENT_NODE"
        fi
    fi

    # 5. Detect full application recovery

    if [[ "$REPLACEMENT_SCHEDULED" == true ]]; then

        REPLACEMENT_READY=$(
            jq -r --arg pod "$REPLACEMENT_POD" \
                '
                [
                  .items[]
                  | select(.metadata.name == $pod)
                  | any(.status.conditions[]?;
                      .type == "Ready" and .status == "True")
                ][0] // false
                ' <<< "$CURRENT_PODS"
        )

        DEPLOYMENT_JSON=$(kubectl get deployment "$DEPLOYMENT" \
            -n "$NAMESPACE" -o json)

        READY_REPLICAS=$(jq -r '.status.readyReplicas // 0' \
            <<< "$DEPLOYMENT_JSON")

        if [[ "$REPLACEMENT_READY" == true &&
              "$READY_REPLICAS" -ge "$DESIRED_REPLICAS" ]]; then

            RECOVERY_COMPLETE=true
            mark "T4 - All desired replicas are Ready"

            log "=============================================="
            log "APPLICATION RECOVERY COMPLETE"
            log "Total recovery duration: ${DURATION}s"
            log "Replacement pod: $REPLACEMENT_POD"
            log "Replacement node: $REPLACEMENT_NODE"
            log "Ready replicas: $READY_REPLICAS / $DESIRED_REPLICAS"
            log "=============================================="

            kubectl get pods -n "$NAMESPACE" -l "$SELECTOR" -o wide

            break
        fi
    fi

    # 6. Periodic progress update

    if (( NOW - LAST_HEARTBEAT >= 10 )); then

        READY_COUNT=$(jq \
            '[.items[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True"))] | length' \
            <<< "$CURRENT_PODS")

        log "Monitoring | Elapsed: ${DURATION}s | Node: $CURRENT_NODE_STATUS | Ready pods: $READY_COUNT/$DESIRED_REPLICAS"

        LAST_HEARTBEAT=$NOW
    fi

    sleep "$POLL_INTERVAL"

done

# --------------------------------------------------
# Final summary
# --------------------------------------------------

echo
log "Recovery monitoring finished."
log "Start timestamp: $START_TIMESTAMP"
log "Log file: $LOG_FILE"

if [[ "$RECOVERY_COMPLETE" == true ]]; then
    log "RESULT: SUCCESS"
    exit 0
else
    log "RESULT: INCOMPLETE - Review the timeline and cluster state."
    kubectl get nodes -o wide
    kubectl get pods -n "$NAMESPACE" -l "$SELECTOR" -o wide
    exit 1
fi
```

Save the file.

Make it executable:

```bash
chmod +x monitor-recovery.sh
```

## Step 3: Understand the timestamps

The script records the following milestones:

| Timestamp | Event |
|---|---|
| T0 | We initiate the VM shutdown and press Enter in the monitoring terminal. |
| T1 | Kubernetes marks the worker node `NotReady` or `Unknown`. |
| T2 | The original application pod disappears from the Kubernetes API. |
| T3 | The replacement pod is scheduled on a surviving worker. |
| T4 | The replacement is Ready and all desired Deployment replicas are Ready. |

Our primary measurement is:

**Total recovery duration = T4 - T0**

We also want to understand the individual stages:

- Failure detection: T1 - T0
- Time from detected failure to original pod removal: T2 - T1
- Replacement scheduling and readiness: T4 - T2

The T2 measurement is when the original pod disappears from the API, not necessarily the exact instant eviction begins.

**Measurement note:** T0 is an operator timestamp. We will press Enter immediately after initiating the shutdown in the cloud console. This gives us a practical measurement, with a small amount of human reaction-time error.

## Step 4: Run the monitoring script

Run:

```bash
./monitor-recovery.sh azure-worker
```

The script will:

1. Verify the target node is Ready.
2. Confirm exactly one application pod is running on that node.
3. Verify all three application replicas are Ready.
4. Display the initial pod placement.
5. Wait for us to initiate the VM shutdown.

## Step 5: Stop the Azure worker VM

While the monitoring script is waiting:

1. Open the Azure cloud console.
2. Locate the VM hosting `azure-worker`.
3. Initiate a VM shutdown.
4. Return to the KodeBox terminal.
5. Press Enter immediately after initiating the shutdown.

The monitoring script will now observe the Kubernetes recovery process.

**Do not cordon the node or manually delete its application pod.** This experiment must use an actual VM shutdown.

## Step 6: Observe the recovery

The script will report:

- When the Azure node becomes unavailable.
- When the original application pod disappears.
- When a replacement pod is scheduled.
- Which surviving cloud receives the replacement.
- When all three replicas are Ready again.

The replacement can be scheduled on either AWS or GCP.

After recovery, inspect the final state:

```bash
kubectl get nodes -L cloud,app-placement -o wide
```

```bash
kubectl get pods -l app=multi-cloud-demo -o wide
```

```bash
kubectl get deployment multi-cloud-demo
```

**Expected outcome:**

- Azure is unavailable.
- AWS and GCP remain Ready.
- The replacement pod runs on AWS or GCP.
- The Deployment returns to three Ready replicas.

The final placement does not have to be evenly distributed across the surviving clouds. The important result is that the replacement runs on a healthy, eligible worker.

## Step 7: Review the recovery log

The monitoring script automatically creates a timestamped log file.

Example:

```text
recovery-20261201T153000Z.log
```

Review it:

```bash
cat recovery-*.log
```

Record the actual recovery duration and the individual timestamps for the final demonstration report.

---

# 8. Verify Application Availability During Failure

**Objective:** Demonstrate that the application can continue serving requests through its Kubernetes Service while one worker VM is unavailable.

Replica recovery and application availability are two related but different measurements.

The application may continue serving requests from the surviving replicas even while Kubernetes is still replacing the unavailable replica.

For a separate availability test, create a temporary client before initiating the VM shutdown:

```bash
kubectl run availability-client \
  --image=curlimages/curl:latest \
  --restart=Never \
  --overrides='{"spec":{"nodeSelector":{"kubernetes.io/hostname":"aws-worker"}}}' \
  --command -- sh -c '
    while true; do
      echo "Timestamp: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
      curl -sS --max-time 5 \
        -w "\nHTTP Status: %{http_code}\n" \
        http://multi-cloud-demo/api/info \
      || echo "Request failed"
      sleep 2
    done
  '
```

Inspect its output:

```bash
kubectl logs -f availability-client
```

Observe the requests before, during and after the VM shutdown.

**What this verifies:**

- The Service continues routing requests to healthy application replicas.
- The application remains accessible through its stable ClusterIP Service.
- A worker failure does not necessarily cause total application unavailability.

Clean up the temporary client after the test:

```bash
kubectl delete pod availability-client
```

**Important:** This is a separate availability observation. The recovery monitor's T4 measures when the desired replica count is restored, not when the application first becomes available through the surviving replicas.

---

# 9. Restore the Azure Worker

**Objective:** Return the Azure VM and its Kubernetes worker node to the cluster.

Once the recovery experiment is complete:

1. Start the Azure VM from the cloud console.
2. Wait for its K3s agent to reconnect.
3. Verify that the node returns to Ready.

Run:

```bash
kubectl get nodes -o wide
```

Inspect the labels:

```bash
kubectl get nodes -L cloud,app-placement
```

The Azure worker should return with:

```text
cloud=azure
app-placement=active
```

If the node returns Ready but is missing its workload-placement label, restore it:

```bash
kubectl label node azure-worker app-placement=active --overwrite
```

**Important:** Restoring a worker does not automatically redistribute existing application pods across clouds. Kubernetes does not automatically rebalance a Deployment simply because another node becomes available.

---

# 10. Final Cluster Health Verification

Run the following commands after restoring the infrastructure:

```bash
kubectl get nodes -L cloud,app-placement -o wide
```

```bash
kubectl get deployment multi-cloud-demo
```

```bash
kubectl get pods -l app=multi-cloud-demo -o wide
```

```bash
kubectl get svc multi-cloud-demo
```

Confirm that:

- All four cluster nodes are Ready.
- All three worker nodes have their correct cloud labels.
- All three workers have `app-placement=active`.
- The Deployment reports three desired and three available replicas.
- All three application replicas are Running and Ready.
- The Service exists and selects the application pods.
- The Azure worker has rejoined the cluster.

---

# 11. Recovery Results and Measurements

After the actual VM shutdown experiment, record the observed results.

| Measurement | Observed value |
|---|---|
| Failed worker | Azure |
| Original pod | To be recorded |
| Replacement pod | To be recorded |
| Replacement cloud | AWS / GCP |
| T0: VM shutdown initiated | To be recorded |
| T1: Node marked unavailable | To be recorded |
| T2: Original pod removed | To be recorded |
| T3: Replacement scheduled | To be recorded |
| T4: All replicas Ready | To be recorded |
| Total recovery duration (T4 - T0) | To be calculated |

Also record:

- Whether the Service remained accessible during the failure.
- Whether any requests failed.
- Whether the replacement pod passed its readiness probe successfully.
- Whether the actual recovery duration matched expectations.

If recovery takes longer than expected, use the timestamps to identify whether the delay came from failure detection, pod eviction, scheduling, image pulling or container readiness.

Do not change node-monitoring settings blindly. Use the observed timeline to decide whether additional tuning is necessary.

---

# 12. Summary of Final Tests

| Test | Objective |
|---|---|
| Cluster health | Verify that all cloud workers are connected and Ready |
| Initial workload distribution | Deploy replicas across AWS, Azure and GCP |
| Service-level traffic test | Verify that requests reach replicas across clouds |
| Custom workload placement | Control scheduling by changing `app-placement` node labels |
| Actual worker VM shutdown | Simulate a real infrastructure failure |
| Node failure detection | Measure how long Kubernetes takes to identify the unavailable worker |
| Pod eviction and replacement | Observe the unavailable pod being removed and replaced |
| Recovery duration | Measure the time until all three replicas are Ready |
| Application availability | Verify that healthy replicas continue serving requests |
| Worker restoration | Bring the failed VM back into the cluster |
| Final health verification | Confirm the cluster and application return to a healthy state |

---

# Final Outcome

The final testing phase demonstrates that a single K3s Kubernetes cluster, with its control plane hosted on KodeBox and worker nodes distributed across AWS, Azure and GCP, can:

1. Schedule application workloads across multiple cloud providers.
2. Route requests to application replicas through a Kubernetes Service.
3. Control workload placement using node labels without modifying the Deployment.
4. Detect an actual worker VM failure.
5. Automatically recreate an unavailable application replica on another eligible cloud.
6. Restore the desired replica count and measure the recovery duration.
7. Continue serving application requests through surviving replicas during a worker failure.

Together, these tests validate the core multi-cloud scheduling, networking, workload-placement and infrastructure-failure-recovery capabilities of the project.

**Final demonstration takeaway:** The project uses one Kubernetes control plane to manage workloads across three cloud providers. When one worker VM becomes unavailable, Kubernetes detects the failure, replaces the affected application replica on a surviving cloud and restores the desired application state.