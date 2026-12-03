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

## issue 4: networking issue involving **K3s API endpoint discovery, kubelet communication, and reverse tunnels**

initial issue was `#1` where we had an API networking and routing problem. The Kubernetes Service IP `10.43.0.1:443` was not working correctly for local pods.

the workaround we used was:

```bash
advertise-address: "10.170.64.48" # private ip
node-external-ip: "35.219.159.14" # public ip
```

 The intention was to separate the internal API address from the public address of the control plane. This restored communication for several Kubernetes system components, including CoreDNS and Traefik.

this exposed another problem!

### **K3s reverse tunnels and kubelet communication problem**

### **Problem:**

We noticed that commands such as:

```bash
kubectl exec
kubectl logs
kubectl port-forward
```

were failing with errors similar to: `502 Bad Gateway`

The API server of the control plane was trying to communicate with the kubelet on a worker node (either aws, azure, gcp), but the connection was failing.

we saw an error involving: `dial tcp 3.85.113.231:10250: i/o timeout`

The important thing was that ++Kubernetes normally uses a reverse tunnel in K3s to facilitate communication between the control plane and worker nodes++.

The worker establishes a connection back to the control plane using ++**K3s's remotedialer mechanism**++. This means the control plane doesn't necessarily need direct inbound connectivity to every worker's kubelet port.

in aws worker, we noticed that initially it connected to: `wss://35.219.159.14:6443/v1-k3s/connect` (api server via the public ip of kodebox) and this was intended.

But after connecting, K3s automatically discovered  & switched to another API endpoint and attempted to use:

```bash
10.170.64.48:6443
```

The AWS worker could reach the public IP, but it could not route to the private KodeBox address, which ofcourse makes sense.

Consequently:

1. The worker initially connected to the public API endpoint.
2. K3s advertised/discovered the private API endpoint.
3. The worker switched to attempting that private endpoint.
4. The connection timed out.
5. The reverse tunnel became unusable.
6. Operations such as `kubectl exec` failed with 502 errors.

### **diagnosis:**

we tried using an experimental flag on the worker, but it did not solve the problem:

```bash
disable-apiserver-lb: true
```

Why? Because this setting controls the client-side API load balancer. It does not solve the separate problem of K3s advertising an unreachable endpoint for reverse-tunnel communication.

### **actual solution: advertise the public IP, while also doing something about issue #1**

We needed all workers to consistently discover the publicly reachable API endpoint. So we changed the K3s server configuration to:

```bash
advertise-address: "public IP"
```

Now the control plane advertised its public IP instead of its private IP. That solved the endpoint-discovery problem, but it introduced a new consideration.

#### **The DNAT workaround (to fix a related problem)**

now, **what happens to components running locally on the control plane that still need to access the Kubernetes API through its internal Service IP?**

We needed to preserve that connectivity without reverting to advertising the private IP and this is where we did a workaround.

> Destination NAT. It rewrites the *destination* IP (and/or port) of a packet as it comes into your Linux vm, before the kernel decides where to send it. Basically: "Packet was addressed to X, but I'm gonna redirect it to Y."  
>
> **Classic use case:** You've got a server on a private network `192.168.1.50:80`), and you want people hitting your public IP on port 8080 to reach it. That's port forwarding, and it's DNAT.
>
> **Where it lives:** The `nat` table, in the `PREROUTING` chain (for traffic coming in from outside) or `OUTPUT` (for traffic generated locally on the box).
>
> Example:  
>
> ```bash
> iptables -t nat -A PREROUTING -i eth0 -p tcp --dport 8080 \
>   -j DNAT --to-destination 192.168.1.50:80
> ```
>
> Translation: "Anything coming in on `eth0`, `TCP`, port `8080`, rewrite its destination to `192.168.1.50:80`."  
>
> THE MODERN WAY OF DOING THIS - `nftables`  
>
> ```bash
> nft add rule ip nat prefrouting tcp dport 8080 dnat to 192.168.1.50:80  
> ```

We added narrowly scoped iptables DNAT rules on the control-plane machine. The objective was to preserve local API connectivity while keeping the public address as the advertised endpoint.

2 important cases here:

##### a. pod-originated api traffic

Kubernetes system components running inside control-plane pods were trying to access the default k8s service IP:

```
10.43.0.1:443
```

We added a rule in the NAT `PREROUTING` chain (for traffic coming in from outside) to redirect traffic originating from the control-plane pod subnet:

```bash
Destination: 10.43.0.1:443
Target:      10.170.64.48:6443
```

```bash
Control-plane pod (10.42.0.0/24)
       |
       | Request to 10.43.0.1:443 (k8s service ip)
       |
       v
iptables DNAT (PREROUTING)
       |
       | Rewrite destination (10.43.0.1:443 → 10.170.64.48:6443)
       v
10.170.64.48:6443 
       |
       v
K3s API server
```

> Whenever traffic from the control-plane pod subnet tries to reach `10.43.0.1:443`, rewrite its destination to `10.170.64.48:6443`.

This allowed local pods to continue reaching the API server through the Kubernetes Service IP. The important detail is that ++we scoped this rule to the control-plane pod subnet++:

```
10.42.0.0/24
```

We did not redirect all traffic indiscriminately.

##### b. host-originated api traffic

Processes running directly on the control-plane host could attempt to access the public API address (hairpin-routing problem we had previously):

```
35.219.159.14:6443
```

that traffic needed to reach the local API server, so we added a second DNAT rule in the NAT `OUTPUT` chain (for traffic generated locally) and intercept host-originated traffic: 

```bash
Destination: 35.219.159.14:6443
Target:      10.170.64.48:6443
```

therefore, the flow became:

```bash
Control-plane host
       |
       | Request to 35.219.159.14:6443
       |
       v
iptables DNAT (OUTPUT)
       |
       | Rewrite destination
       v
10.170.64.48:6443
       |
       v
K3s API server
```

So the request goes directly to the local API server instead of relying on a public-IP hairpin route.

#### making the DNAT rule persistent

Instead of installing `netfilter-persistent` or restoring an entire iptables snapshot, we created a small dedicated script:

```
/usr/local/sbin/k3s-api-hairpin-rules.sh
```

We also created a systemd service:

```
/etc/systemd/system/k3s-api-hairpin-rules.service
```

This ensured that the rules were applied automatically when the machine booted.

The important design decision was to persist only the rules we needed, rather than overwrite the machine's entire NAT configuration.

#### worker originated traffic:

```bash
worker -----> public api endpoint -----> k3s api
```

Workers establish their K3s reverse tunnels using the reachable public endpoint rather than the unreachable private address.

### lessons

There are three separate networking concepts involved here:

| Component                             | What it does                                                                      | What was wrong                                                                     |
| ------------------------------------- | --------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| Kubernetes API endpoint advertisement | Tells clients and cluster components which API address to use                     | Private IP was advertised even though remote workers couldn't reach it             |
| DNAT / iptables                       | Rewrites packet destinations to preserve local connectivity                       | Local traffic needed to reach the API server despite the public advertised address |
| K3s reverse tunnel                    | Allows the control plane to communicate with worker-side services such as kubelet | Workers were switching to an unreachable private endpoint                          |

We did not solve the problem by opening the kubelet port on every worker. We fixed the API endpoint discovery so that K3s reverse tunnels could use a reachable address, while preserving local API connectivity with narrowly scoped DNAT rules.

### simplification

| Who is connecting?           | What address do they use? | What did we do?                                             |
| ---------------------------- | ------------------------- | ----------------------------------------------------------- |
| AWS/Azure/GCP workers        | `35.219.159.14:6443`      | Advertise the public IP so workers use a reachable endpoint |
| Control-plane pods           | `10.43.0.1:443`           | DNAT PREROUTING to the local API server                     |
| Control-plane host processes | `35.219.159.14:6443`      | DNAT OUTPUT to the local API server                         |

---

