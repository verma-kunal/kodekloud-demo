# issue 1: when configuring the control plane on kodebox, kubesystem pods couldn't communicate with the API server.

### **Problem:**

K3s system components were experiencing timeouts when communicating with the Kubernetes API through the `kubernetes` Service (`10.43.0.1:443`).

error observed in metrics server logs (which was also crashing):

```
unable to load configmap based request-header-client-ca-file
dial tcp 10.43.0.1:443: i/o timeout
```

### **Diagnosis:**

The Kubernetes Service endpoint pointed to the control plane's public IP (`35.219.159.14:6443`), basically kodebox's public IP.

Connectivity tests showed that the API server was reachable through localhost and the private IP, but timed out through its public IP. ++This suggested a public-IP hairpin routing issue.++ (The control plane was trying to reach its own API server through its public IP. The environment appeared unable to route that connection back to the same machine)

We tested connectivity:

| Address              | Result    |
| -------------------- | --------- |
| `127.0.0.1:6443`     | Reachable |
| `10.170.64.48:6443`  | Reachable |
| `35.219.159.14:6443` | Timed out |

### **Resolution:**

Added `advertise-address: "10.170.64.48"` to the K3s server configuration while retaining `node-external-ip: "35.219.159.14"`. In K3s, this setting controls the address advertised by the API server for cluster communication.

By setting `advertise-address` to the private IP, we told K3s to advertise the API server using its internal address instead.

| Setting             | What it tells K3s                                                  |
| ------------------- | ------------------------------------------------------------------ |
| `advertise-address` | Which IP the API server should advertise for cluster communication |
| `node-external-ip`  | Which external IP should be advertised for this Kubernetes node    |

**In one sentence:** We added `advertise-address` so internal Kubernetes components could reach the API server through the machine's private IP instead of trying to loop back through its public IP.

### why did this help?

We separated the internal API server address from the externally advertised node address.

In simple terms: internal cluster communication could use the private IP, while the public IP remained available for external connectivity.

### **Outcome:**

CoreDNS, Traefik and other system components recovered.

## issue 2: **Metrics Server couldn't scrape the kubelet**

### **Problem:**

Even after resolving the API connectivity issue, Metrics Server continued restarting and wasn't becoming Ready.

error observed in logs:

```
Failed to scrape node,
timeout to access kubelet

Get "https://35.219.159.14:10250/metrics/resource":
context deadline exceeded
```

### **Diagnosis:**

Metrics Server needs to contact the kubelet over port `10250` to collect those metrics. Our Metrics Server was trying to reach the kubelet using the public IP again `ExternalIP`).

Direct connectivity tests to the kubelet through its private IP and localhost returned `401 Unauthorized`, confirming that the endpoint was reachable but required authentication. 

The public IP connection was timing out. Inspection of the Metrics Server deployment revealed that it preferred `ExternalIP` over `InternalIP`.

```
--kubelet-preferred-address-types=ExternalIP,InternalIP,Hostname
```

This setting tells Metrics Server which node address to prefer when contacting the kubelet. It was prioritizing `ExternalIP`, which was causing the problem.

### **Resolution:**

Changed the deployment argument:

```
--kubelet-preferred-address-types=InternalIP,ExternalIP,Hostname
```

Metrics Server now prefers the private IP instead of the public IP when contacting the kubelet.

### **Outcome:**

Metrics Server became `1/1 Running`. Verified successful CPU and memory metric collection using `kubectl top nodes`.

> ### concepts we learned:
>
> 1. nat hairpinning
>
> Imagine you are sitting inside your house and want to reach your own house.
>
> Instead of walking to another room, you leave your house, go out to the street, and try to enter through your front door.
>
> That's essentially what happened here.
>
> The control plane was trying to reach itself through its public IP. The networking environment appeared unable to route that traffic back correctly.
>
> This is commonly called *NAT hairpinning* or *NAT loopback*.  

## issue 3: **various permission related issues when using azure**

- `Premium_LRS` OS disk is prohibited by kodekl

