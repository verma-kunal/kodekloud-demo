# Issues Encountered During Setup

This document records the main issues encountered while setting up the multi-cloud Kubernetes cluster, how they were diagnosed, and what was done to resolve them.

## Issue 1: Kubernetes System Pods Could Not Communicate with the API Server

### Problem

K3s system components running on the KodeBox control-plane node were experiencing timeouts when communicating with the Kubernetes API through the default Kubernetes Service IP (`10.43.0.1:443`).

One of the errors observed in the Metrics Server logs was:

```text
unable to load configmap based request-header-client-ca-file
dial tcp 10.43.0.1:443: i/o timeout
```

### Diagnosis

The Kubernetes Service endpoint was pointing to the control plane's public IP (`35.219.159.14:6443`).

Connectivity tests showed that the API server was reachable through localhost and the private IP, but timed out through the public IP.

| Address | Result |
|---|---|
| `127.0.0.1:6443` | Reachable |
| `10.170.64.48:6443` | Reachable |
| `35.219.159.14:6443` | Timed out |

This indicated a possible public-IP hairpin routing issue. The control plane was attempting to reach its own API server through its public IP, but the networking environment could not route that connection back correctly.

### Initial Resolution

We initially configured the K3s server with:

```yaml
advertise-address: "10.170.64.48"
node-external-ip: "35.219.159.14"
```

This separated the private API server address from the public address of the control-plane node.

The change restored communication for several Kubernetes system components, including CoreDNS and Traefik.

However, this was not the final solution. Advertising the private address introduced a separate connectivity problem for remote workers, which is covered in Issue 4.

---

## Issue 2: Metrics Server Could Not Scrape the Kubelet

### Problem

Even after resolving the initial API connectivity issue, Metrics Server continued restarting and could not become Ready.

The logs showed errors similar to:

```text
Failed to scrape node,
timeout to access kubelet

Get "https://35.219.159.14:10250/metrics/resource":
context deadline exceeded
```

### Diagnosis

Metrics Server collects resource metrics by communicating with the kubelet on each node over port `10250`.

Our deployment was configured to prefer the node's public IP when connecting to the kubelet:

```yaml
--kubelet-preferred-address-types=ExternalIP,InternalIP,Hostname
```

The public IP connection was timing out. However, connectivity tests to the private IP and localhost returned `401 Unauthorized`, confirming that the endpoint was reachable but required authentication.

### Resolution

We changed the Metrics Server argument to prefer the private IP:

```yaml
--kubelet-preferred-address-types=InternalIP,ExternalIP,Hostname
```

This allowed Metrics Server to communicate with the kubelet using the node's internal address.

### Outcome

Metrics Server became `1/1 Running`. We verified successful CPU and memory metric collection using:

```bash
kubectl top nodes
```

---

## Issue 3: Azure Infrastructure Provisioning and Permission Issues

### Problem

While provisioning the Azure worker infrastructure, we encountered restrictions related to the permissions and resource configurations available in the KodeKloud playground.

One specific issue was that the `Premium_LRS` OS disk configuration was not permitted.

### Resolution

We adjusted the infrastructure configuration to use a disk option supported by the playground environment.

This highlighted the need to account for the resource and permission restrictions of managed cloud playgrounds when writing Terraform configurations.

---

## Issue 4: K3s API Endpoint Discovery and Reverse Tunnel Connectivity

### Problem

After configuring the control plane to advertise its private IP (Issue 1), the remote workers could initially connect to the public API endpoint. However, K3s subsequently discovered and attempted to use the private API address.

The AWS worker, for example, initially connected to:

```text
wss://35.219.159.14:6443/v1-k3s/connect
```

But it later attempted to connect to:

```text
10.170.64.48:6443
```

The worker could reach the public IP but could not route to the private KodeBox address.

As a result, K3s reverse-tunnel communication became unusable. Kubernetes operations such as the following started failing with `502 Bad Gateway` errors:

```bash
kubectl exec
kubectl logs
kubectl port-forward
```

We also observed connection timeouts when the API server attempted to communicate with worker-side kubelet services.

### Understanding the Problem

K3s uses its remotedialer mechanism to establish reverse tunnels between worker nodes and the control plane.

Workers establish connections back to the control plane, allowing it to communicate with worker-side services without requiring direct inbound connectivity to every worker's kubelet port.

The issue was that remote workers were discovering an API endpoint they could not reach.

The sequence was:

1. The worker initially connected through the public API endpoint.
2. K3s advertised or discovered the private API endpoint.
3. The worker attempted to use the private endpoint.
4. The connection timed out because the private address was not reachable from the cloud playground.
5. Reverse-tunnel communication became unusable.
6. Operations such as `kubectl exec` and `kubectl logs` failed.

We also tested the following worker-side option:

```yaml
disable-apiserver-lb: true
```

However, this did not solve the problem. It controls the client-side API load balancer, not the separate issue of workers discovering an unreachable API endpoint.

### Resolution: Advertise the Public API Address

We changed the K3s server configuration to advertise the control plane's public IP:

```yaml
advertise-address: "35.219.159.14"
node-external-ip: "35.219.159.14"
```

This ensured that remote workers consistently discovered an API endpoint they could reach.

However, this brought back the original local connectivity issue: components running on the control-plane machine still needed to reach the API server through the Kubernetes Service IP, and host-originated traffic could encounter the public-IP hairpin routing problem.

To address this, we added narrowly scoped DNAT rules on the control-plane machine.

### DNAT Workaround for Local API Connectivity

We used destination NAT (DNAT) to redirect specific local traffic to the API server's private address while keeping the public IP as the advertised endpoint.

There were two cases to handle.

#### A. Pod-originated API traffic

Kubernetes system components running inside control-plane pods were trying to access the default Kubernetes Service IP:

```text
10.43.0.1:443
```

We added a rule in the NAT `PREROUTING` chain to redirect traffic originating from the control-plane pod subnet (`10.42.0.0/24`) to the API server's private address:

```text
Destination: 10.43.0.1:443
Target:      10.170.64.48:6443
```

This preserved API connectivity for local Kubernetes system pods without redirecting traffic from other sources indiscriminately.

#### B. Host-originated API traffic

Processes running directly on the control-plane host could also attempt to access the API server through its public address:

```text
35.219.159.14:6443
```

We added a second rule in the NAT `OUTPUT` chain to redirect this locally generated traffic:

```text
Destination: 35.219.159.14:6443
Target:      10.170.64.48:6443
```

This allowed host-originated requests to reach the local API server directly instead of relying on public-IP hairpin routing.

### Making the Rules Persistent

Rather than restoring an entire iptables configuration, we created a dedicated script:

```text
/usr/local/sbin/k3s-api-hairpin-rules.sh
```

We also created a systemd service:

```text
/etc/systemd/system/k3s-api-hairpin-rules.service
```

This ensures that the required rules are automatically applied when the control-plane machine boots.

We chose to persist only the specific rules needed for this setup rather than overwrite the machine's entire NAT configuration.

### Outcome

The final configuration allowed remote workers to connect to the control plane through its public IP while preserving local API connectivity for control-plane pods and host processes.

We did not resolve the issue by opening the kubelet port on every worker. Instead, we corrected API endpoint discovery and preserved local connectivity through targeted DNAT rules.

### Summary of the Networking Changes

| Component | Required connectivity | Solution |
|---|---|---|
| AWS, Azure and GCP workers | Public control-plane API endpoint | Advertise the public IP |
| Control-plane pods | Kubernetes Service IP (`10.43.0.1:443`) | DNAT through `PREROUTING` |
| Control-plane host processes | Public API address | DNAT through `OUTPUT` |
| K3s reverse tunnels | Reachable API endpoint | Keep workers connected through the public IP |

These changes resolved the interaction between API endpoint discovery, local API connectivity, and K3s reverse-tunnel communication in this environment.