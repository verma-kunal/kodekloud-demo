# notes

## the actual task

- control plane setup in kodebox
- 3 worker nodes: each in aws, azure, gcp environment
- 1 application deployed & multiple replicas spread across the worker nodes

> goal: proving that we can run kubernetes across multiple clouds (& demoing the latest features of kodekloud)

### 2 important failure modes to showcase & how that'll be handled

- **Demonstrate workload placement:** Your application is running on AWS. You change the placement label, and Kubernetes schedules it on Azure instead.
- **Demonstrate cloud failure:** Your AWS worker goes offline. Kubernetes detects the failure and reschedules the application's pods on the remaining available nodes.

## initial understanding of the setup

- kodebox config we need:
  - Ubuntu 24.04 VM
  - 4gb ram (pro size)

> learning note:  
>
> K3s is a lightweight Kubernetes distribution. packaged version of Kubernetes that simplifies installation and operation  
>
> When you install K3s in server mode, it packages and configures all the control plane components for us.  
>
> The control-plane machine will run:
>
> - Kubernetes API Server
> - Scheduler
> - Controller Manager
> - K3s datastore
> - Kubelet
> - Containerd (container runtime)
> - Flannel (CNI networking)
>
> **An important distinction:** K3s calls its control-plane installation a *server*. Worker machines run K3s in *agent* mode.

### public vs private IPs > solving the problem of nodes being accessible to each other

- normal k3s nodes sit in a private network (same VPC/LAN)
- in our case, we need to the control plane accessible by workers from outside (public IPs)
- we'll need public IPs for all four environments that we'll have.

### solving pod <> pod communication problem (pod networking accessible across these machines)

- we'll use [k3s embedded multi-cloud solution](https://docs.k3s.io/networking/distributed-multicloud#embedded-k3s-multicloud-solution)
- it uses wireguard to establish a VPN mesh for cluster traffic.

> WireGuard is a VPN technology.
>
> It creates encrypted tunnels between machines, allowing them to communicate securely even when they're on completely different networks.  
>
> In our case:
>
> 1. Each machine has a public IP address.
> 2. K3s uses those public IPs to establish connectivity.
> 3. Flannel uses WireGuard to encrypt cluster network traffic.
> 4. Pods running on different machines can communicate over this overlay network.
>
> how?  
>
> ```bash
> --node-external-ip=<SERVER_EXTERNAL_IP>
> --flannel-backend=wireguard-native
> --flannel-external-ip
> ```
>
> - `--node-external-ip`: Tells Kubernetes the public IP through which this node can be reached.
> - `--flannel-backend=wireguard-native`: Flannel is the CNI (the thing giving pods IPs and routing between nodes). The default backend is `VXLAN`, unencrypted. This swaps in WireGuard.
> - `--flannel-external-ip`: Tells flannel to build the tunnel endpoints from the external IP instead of the private one. Without it, WireGuard would try to connect to private IPs and silently fail across clouds. That's the classic "nodes Ready but pods can't talk" bug.

- The worker nodes will eventually need their own `--node-external-ip` setting too.  
  ```bash
  --node-external-ip=<AGENT_EXTERNAL_IP>
  ```

### firewall config we need in all machines

- 6443 (tcp)
  - kubernetes API server port
  - worker agents should be able to connect to the api server
- 51820 (udp)
  - this is the default IPIP4 WireGuard networking port used by Flannel.
  - nodes need to communicate with each other through this port to establish encrypted networking tunnels.

| Port  | Protocol | Source                     | Destination |
| ----- | -------- | -------------------------- | ----------- |
| 6443  | TCP      | AWS, Azure, GCP worker IPs | KodeBox     |
| 51820 | UDP      | All worker IPs             | KodeBox     |
| 51820 | UDP      | Other worker IPs           | Each worker |

Also, these are two different firewall layers:

- KodeBox's external firewall: controls traffic reaching the server from outside.
- Ubuntu's UFW firewall: controls traffic at the operating-system level.

![image](./assets/diagram.png)

## 1. setup control plane on kodebox

k3s config options (using configuration file)

```bash
# Give the control-plane node a meaningful name
node-name: kodebox-control-plane

# Public IP of the KodeBox server
node-external-ip: "SERVER_PUBLIC_IP"

# Private IP for the Kubernetes API service endpoint
advertise-address: "PRIVATE_IP"

# Use WireGuard for encrypted multi-cloud networking
flannel-backend: wireguard-native

# Tell Flannel to use external IPs for node-to-node traffic
flannel-external-ip: true

# Identify where this node is running
node-label:
  - "cloud=kodebox"
```

> #### incase of restarting the kodebox environment, follow the steps to configure the new IP:
>
> 1. get the new IP
> 2. add to the config file
> 3. restart the k3s service:
>
> ```bash
> sudo systemctl restart k3s
> sudo systemctl status k3s
> sudo k3s kubectl get nodes -o wide
> ```
>
> Check that the node is `Ready` and its external IP reflects the new address.  
>
> NOTE: we'll need to update the k3s server endpoint in the worker nodes's configuration as well.  
>
> Sequence:
>
> 1. Start KodeBox.
> 2. Get its new public IP.
> 3. Update `node-external-ip`.
> 4. Restart K3s.
> 5. Verify node health.
> 6. Update worker connection endpoints and networking as necessary.
>
> verify the private IP:  
>
> ```bash
> ip -4 -br addr
> ```
>
> verify current public IP:
>
> ```bash
> curl -4 -s https://ifconfig.me
> echo
> ```
>
> NOTE: if the private IP remains the same as already configured, will not touch it. Will only update the public IP in the K3S config.  
>
> updating & verifying commands:
>
> ```bash
> sudo sed -i \
>   's/35.219.139.76/35.219.164.170/' \
>   /etc/rancher/k3s/config.yaml
>
> sudo grep -nE '^(node-ip|node-external-ip|advertise-address|flannel-external-ip|flannel-backend):' \
>   /etc/rancher/k3s/config.yaml
> ```

install k3s (which will use the configuration file)

```bash
curl -sfL https://get.k3s.io | sudo sh -
```

check the status

```bash
sudo systemctl status k3s
```

output of the nodes

```bash
NAME                    STATUS   ROLES           AGE    VERSION        INTERNAL-IP    EXTERNAL-IP     OS-IMAGE             KERNEL-VERSION           CONTAINER-RUNTIME
kodebox-control-plane   Ready    control-plane   4m6s   v1.37.2+k3s1   10.170.64.48   35.219.159.14   Ubuntu 24.04.5 LTS   7.0.0-1017-gcp (amd64)   containerd://2.3.7-k3s1
```

output of pods

```bash
NAME                                      READY   STATUS      RESTARTS        AGE
coredns-577d995dff-rm94k                  1/1     Running     0               39m
helm-install-gateway-api-crd-hc85n        0/1     Completed   7 (15m ago)     39m
helm-install-traefik-7ccd4                0/1     Completed   8 (8m49s ago)   39m
helm-install-traefik-crd-rjftp            0/1     Completed   7 (15m ago)     39m
local-path-provisioner-56c6584955-glkhg   1/1     Running     10 (13m ago)    39m
metrics-server-778c4649b4-lj828           1/1     Running     0               101s
svclb-traefik-a8176319-hpbzd              2/2     Running     0               8m35s
traefik-68df944ff7-cfvnb                  1/1     Running     0               8m35s
```

getting the worker node join token from the control plane:

```bash
cat /var/lib/rancher/k3s/server/node-token 
```

> K1053b99f47a91e9299a0f55f7b09d128ac9e8a6aaa827f950c501dd42ff609ba80::server:17199ae424538bf973b5a1ebb8ff6c9e

This is the token the worker will use to authenticate with the server.

## delete unused nodes from the control plane

```bash
kubectl get nodes -o name | grep -v 'kodebox-control-plane' | xargs -r kubectl delete
```

## 2. setup worker node on aws ec2

++inbound rules++

- ssh from my IP
- 51820 (udp) for the wireguard connection (thats how we're connecting to the kodebox node)

++outbound rules++

- default > allow all traffic (internet & kodebox)

> once ec2 is running, note the public IP.  
>
> add the following rules in kodebox firewall:  
>
> 1. 6443 : AWS_PUBLIC_IP : AWS worker <> K3s API
> 2. 51820 : AWS_PUBLIC_IP : AWS worker <> WireGuard

1. load the wireguard kernel. This makes the WireGuard kernel module available for encrypted Flannel networking. K3s requires the WireGuard kernel module to be available on every node when using the `wireguard-native` Flannel backend.

```bash
sudo modprobe wireguard
lsmod | grep wireguard
```

2. the configuration we're installing in the node

| Setting          | Value                              |
| ---------------- | ---------------------------------- |
| Server URL       | `https://<KODEBOX_PUBLIC_IP>:6443` |
| Node token       | Retrieved from KodeBox             |
| Node external IP | `44.204.37.51`                     |
| Node name        | `aws-worker`                       |
| Node label       | `cloud=aws`                        |

```bash
curl -sfL https://get.k3s.io | sudo env \
  K3S_URL="https://35.219.139.76:6443" \
  K3S_TOKEN="$K3S_TOKEN" \
  INSTALL_K3S_VERSION="v1.37.2+k3s1" \
  INSTALL_K3S_EXEC="agent --node-name aws-worker --node-ip PRIVATE_IP --node-external-ip PUBLIC_IP --node-label cloud=aws" \
  sh -
```

- `K3S_URL`: Tells the agent where the control plane is.
- `K3S_TOKEN`: Authenticates the worker with the control plane.
- `INSTALL_K3S_VERSION`: Keeps the agent on the same K3s version as the server. should be same as the control plane node
- `--node-name`: Gives the worker a recognizable name.
- `--node-ip`: Advertises its private IP.
- `--node-external-ip`: Advertises its public IP for cross-cloud communication.
- `--node-label`: Automatically labels this node as an AWS worker.

3. verify the k3s agent installation

```bash
sudo systemctl status k3s-agent
```

4. verify on the kodebox control plane

```bash
NAME                    STATUS   ROLES           AGE     VERSION
aws-worker              Ready    <none>          11m     v1.37.2+k3s1
kodebox-control-plane   Ready    control-plane   4h47m   v1.37.2+k3s1
```

5. verify that pods are being scheduled on different node

```bash
kubectl get po -n kube-system
```

## IMPORTANT: k3s agent mode

we'll be installing K3s in agent mode on the worker nodes, not in server mode.

An agent:

- Runs the kubelet and container runtime.
- Connects to the Kubernetes control plane.
- Registers itself as a node.
- Runs workloads assigned to it.

It does not run the Kubernetes API server or automatically have an administrative kubeconfig.

When you execute `kubectl` on AWS, it looks for a kubeconfig. Without one, it falls back to `localhost:8080`, which explains the connection-refused error.

You could copy a kubeconfig from KodeBox and configure remote access, but that would be unnecessary additional setup.

## 3. setup worker node on google cloud

ports that needs to be open in gcp:

| Direction | Port                 | Protocol | Purpose                                       |
| --------- | -------------------- | -------- | --------------------------------------------- |
| Inbound   | 22                   | TCP      | SSH administration                            |
| Inbound   | 51820                | UDP      | WireGuard traffic from other cluster nodes    |
| Outbound  | 6443                 | TCP      | Connect to KodeBox Kubernetes API             |
| Outbound  | 51820                | UDP      | WireGuard traffic to other cluster nodes      |
| Outbound  | Other required ports | TCP/UDP  | OS updates, DNS and other normal connectivity |

authenticate & login to account:

```bash
gcloud auth login
gcloud config set project PROJECT_NAME
gcloud config list #verify
```

store local IP address (for ssh):

```bash
MY_IP=$(curl -4 -s https://ifconfig.me)

echo "My public IP: $MY_IP"
```

create ssh firewall rule:

```bash
gcloud compute firewall-rules create allow-gcp-worker-ssh \
  --network=default \
  --direction=INGRESS \
  --action=ALLOW \
  --rules=tcp:22 \
  --source-ranges="${MY_IP}/32" \
  --target-tags=gcp-worker
```

```bash
NAME                  NETWORK  DIRECTION  PRIORITY  ALLOW   DENY  DISABLED
allow-gcp-worker-ssh  default  INGRESS    1000      tcp:22        False
```

create wireguard firewall rule:

```bash
gcloud compute firewall-rules create allow-gcp-worker-wireguard \
  --network=default \
  --direction=INGRESS \
  --action=ALLOW \
  --rules=udp:51820 \
  --source-ranges=35.219.139.76/32,add_more_here... \
  --target-tags=gcp-worker
```

This allows WireGuard traffic from:

| Node    | Public IP       |
| ------- | --------------- |
| KodeBox | `35.219.139.76` |
| AWS     | `PUBLIC_IP`     |
| Azure   | `PUBLIC_IP`     |

update the firewall rules to add more IPs:

```bash
gcloud compute firewall-rules update allow-gcp-worker-wireguard \
  --source-ranges=35.219.139.76/32
```

list firewall rules to confirm:

```bash
gcloud compute firewall-rules list

gcloud compute firewall-rules list \
  --format="table(name,network,direction,priority,sourceRanges.list():label=SOURCE_RANGES,allowed[].map().firewall_rule().list():label=ALLOWED,targetTags.list():label=TARGET_TAGS)"
```

```bash
NAME                        NETWORK  DIRECTION  PRIORITY  SOURCE_RANGES     ALLOWED                       TARGET_TAGS
allow-gcp-worker-ssh        default  INGRESS    1000      45.127.44.73/32   tcp:22                        gcp-worker
allow-gcp-worker-wireguard  default  INGRESS    1000      35.219.139.76/32  udp:51820                     gcp-worker
default-allow-icmp          default  INGRESS    65534     0.0.0.0/0         icmp
default-allow-internal      default  INGRESS    65534     10.128.0.0/9      tcp:0-65535,udp:0-65535,icmp
default-allow-rdp           default  INGRESS    65534     0.0.0.0/0         tcp:3389
default-allow-ssh           default  INGRESS    65534     0.0.0.0/0         tcp:22
```

create the vm:

```bash
gcloud compute instances create gcp-worker --project=kkgcplabs01-026 --zone=us-central1-a --machine-type=e2-medium --network=default --subnet=default --network-tier=PREMIUM --maintenance-policy=MIGRATE --provisioning-model=STANDARD --tags=gcp-worker --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud --boot-disk-size=20GB --boot-disk-type=pd-balanced --boot-disk-auto-delete --no-service-account --no-scopes
```

verify the creation:

```bash
gcloud compute instances describe gcp-worker \
  --zone=us-central1-a \
  --format="table(name,status,networkInterfaces[0].networkIP,networkInterfaces[0].accessConfigs[0].natIP)"
```

```bash
NAME        STATUS   NETWORK_IP   NAT_IP
gcp-worker  RUNNING  10.128.0.62  34.72.101.41
```

here:

- internal IP = `NETWORK_IP`
- external IP = `NAT_IP`

ssh into the vm. (this command creates the SSH keys and uses them to SSH into the VM.)

```bash
gcloud compute ssh gcp-worker \
  --project=kkgcplabs01-026 \
  --zone=us-central1-a
```

confirm details from inside the vm:

```bash
hostname
ip -br addr
```

update the kodebox firewall rules to register google cloud vm:

| Protocol | Port  | Source IP (IPv4)   | Purpose        |
| -------- | ----- | ------------------ | -------------- |
| TCP      | 6443  | `gcp_vm_public_ip` | Kubernetes API |
| UDP      | 51820 | `gcp_vm_public_ip` | WireGuard      |

verify the connection from inside the gcp vm:

```bash
nc -vz -w 5 35.219.164.170 6443
nc -vzu -w 5 35.219.164.170 51820
```

if the connection is established, we'll get the following:

```bash
kunalverma@gcp-worker:~$ nc -vz -w 5 35.219.164.170 6443
Connection to 35.219.164.170 6443 port [tcp/*] succeeded!
kunalverma@gcp-worker:~$ 
kunalverma@gcp-worker:~$ nc -vzu -w 5 35.219.164.170 51820
Connection to 35.219.164.170 51820 port [udp/*] succeeded!
kunalverma@gcp-worker:~$ 
```

install k3s in the agent mode & join with kodebox:

```bash
read -rsp "Paste K3s join token: " K3S_TOKEN
echo
```

```bash
curl -sfL https://get.k3s.io | \
  K3S_URL="https://35.219.164.170:6443" \
  K3S_TOKEN="$K3S_TOKEN" \
  INSTALL_K3S_VERSION="v1.37.2+k3s1" \
  INSTALL_K3S_EXEC="agent --node-ip 10.128.0.62 --node-external-ip 34.72.101.41 --node-label cloud=gcp" \
  sh -
```

once its complete, check the k3s agent status & then check the node status on kodebox:

```bash

NAME                                                  STATUS     ROLES           AGE   VERSION
gcp-worker.us-central1-a.c.kkgcplabs01-026.internal   Ready      <none>          51s   v1.37.2+k3s1
kodebox-control-plane                                 Ready      control-plane   23h   v1.37.2+k3s1
```

## 4. setup worker node on azure vm

> 1. Authenticate with Azure and select the correct subscription.
> 2. Identify the region and resource group.
> 3. Create the networking configuration.
>    - Virtual network and subnet.
>    - Network Security Group (NSG).
>    - SSH access on TCP 22.
>    - WireGuard access on UDP 51820.
> 4. Create the Azure VM with a public IP.
> 5. Verify SSH connectivity from your Mac.
> 6. Install and configure the K3s agent.
> 7. Verify the Azure worker appears as `Ready` in KodeBox.

| Port  | Protocol | Direction              | Purpose                |
| ----- | -------- | ---------------------- | ---------------------- |
| 22    | TCP      | Inbound to Azure VM    | SSH access             |
| 51820 | UDP      | Inbound to Azure VM    | WireGuard              |
| 6443  | TCP      | Outbound from Azure VM | KodeBox Kubernetes API |

login with the az cli to the account:

```bash
az login
az account show --output table
```

confirm subscription id:

```bash
az account show --query "{subscription:name, subscriptionId:id, state:state}" -o table
```

Inspect the existing resources (if any, just to be sure):

```bash
az resource list \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --query "[].{Name:name, Type:type, Location:location}" \
  -o table
```

create a network security grp (to control traffic):

```bash
az network nsg create \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --name k3s-azure-nsg \
  --location eastus
```

We'll allow:

| Port  | Protocol | Source              | Purpose   |
| ----- | -------- | ------------------- | --------- |
| 22    | TCP      | Your public IP only | SSH       |
| 51820 | UDP      | KodeBox public IP   | WireGuard |

allow ssh from personal IP:

```bash
az network nsg rule create \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --nsg-name k3s-azure-nsg \
  --name allow-ssh \
  --priority 100 \
  --direction Inbound \
  --access Allow \
  --protocol Tcp \
  --source-address-prefixes 45.127.44.73/32 \
  --source-port-ranges '*' \
  --destination-address-prefixes '*' \
  --destination-port-ranges 22
```

allow wireguard (b/w kodebox & azure vm):

```bash
az network nsg rule create \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --nsg-name k3s-azure-nsg \
  --name allow-wireguard \
  --priority 110 \
  --direction Inbound \
  --access Allow \
  --protocol Udp \
  --source-address-prefixes 35.219.139.76/32 \
  --source-port-ranges '*' \
  --destination-address-prefixes '*' \
  --destination-port-ranges 51820
```

create vnet & subnet:

- **VNet (Virtual Network):** Your Azure VM's private network. It gives your VM a private IP address and lets it communicate with other resources inside that network.
- **Subnet:** A smaller section inside that VNet. It helps organise and isolate resources within the network.

why do we need?

Every Azure VM needs to connect to a virtual network and subnet. That's how Azure provides private networking between VMs and other Azure resources.

++**One important distinction:**++ the VNet and subnet provide the private network. The ++**NSG acts like a firewall**++, controlling which traffic is allowed in and out.

| Resource      | Name / CIDR        |
| ------------- | ------------------ |
| VNet          | `k3s-azure-vnet`   |
| Address space | `10.20.0.0/16`     |
| Subnet        | `k3s-azure-subnet` |
| Subnet range  | `10.20.1.0/24`     |

```bash
az network vnet create \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --name k3s-azure-vnet \
  --location eastus \
  --address-prefixes 10.20.0.0/16 \
  --subnet-name k3s-azure-subnet \
  --subnet-prefixes 10.20.1.0/24
```

attach the nsg to the submnet:

```bash
az network vnet subnet update \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --vnet-name k3s-azure-vnet \
  --name k3s-azure-subnet \
  --network-security-group k3s-azure-nsg
```

verify the association:

```bash
az network vnet subnet show \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --vnet-name k3s-azure-vnet \
  --name k3s-azure-subnet \
  --query "{Subnet:name, NSG:networkSecurityGroup.id, Prefix:addressPrefix}" \
  -o json
```

```bash
{
  "NSG": "/subscriptions/a2b28c85-1948-4263-90ca-bade2bac4df4/resourceGroups/kml_rg_main-955c3aec256f4446/providers/Microsoft.Network/networkSecurityGroups/k3s-azure-nsg",
  "Prefix": "10.20.1.0/24",
  "Subnet": "k3s-azure-subnet"
}
```

create a static public IP:

```bash
az network public-ip create \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --name k3s-azure-public-ip \
  --location eastus \
  --sku Standard \
  --allocation-method Static \
  --version IPv4
```

get the IP address:

```bash
az network public-ip show \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --name k3s-azure-public-ip \
  --query "{Name:name, IP:ipAddress, Allocation:publicIPAllocationMethod, SKU:sku.name}" \
  -o table
```

```bash
Name                 IP           Allocation    SKU
-------------------  -----------  ------------  --------
k3s-azure-public-ip  74.235.7.81  Static        Standard
```

create the vm's network interface & attach 2 things:

- The subnet we created.
- The NSG protecting the subnet.
- The static public IP.

```bash
az network nic create \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --name k3s-azure-nic \
  --location eastus \
  --vnet-name k3s-azure-vnet \
  --subnet k3s-azure-subnet \
  --public-ip-address k3s-azure-public-ip
```

verify the NIC creation & get details:

```bash
az network nic show \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --name k3s-azure-nic \
  --query "{Name:name, PrivateIP:ipConfigurations[0].privateIPAddress, PublicIP:ipConfigurations[0].publicIPAddress.id, NSG:networkSecurityGroup.id}" \
  -o json
```

```bash
{
  "NSG": null,
  "Name": "k3s-azure-nic",
  "PrivateIP": "10.20.1.4",
  "PublicIP": "/subscriptions/a2b28c85-1948-4263-90ca-bade2bac4df4/resourceGroups/kml_rg_main-955c3aec256f4446/providers/Microsoft.Network/publicIPAddresses/k3s-azure-public-ip"
}
```

here's what we have from here:

| Property   | Value                    |
| ---------- | ------------------------ |
| NIC        | `k3s-azure-nic`          |
| Private IP | `10.20.1.4`              |
| Public IP  | `74.235.7.81`            |
| NSG        | Attached at subnet level |

finally, we create the vm:

```bash
az vm create \
  --resource-group kml_rg_main-955c3aec256f4446 \
  --name azure-worker \
  --nics k3s-azure-nic \
  --image Ubuntu2404 \
  --size Standard_B2s \
  --admin-username azureuser \
  --authentication-type ssh \
  --generate-ssh-keys \
  --os-disk-size-gb 30 \
  --storage-sku Standard_LRS
```

This reuses our existing NIC, public IP, VNet, subnet, and NSG. Azure won't need to create another set of networking resources.

- **Disk size:** 30 GB meets Ubuntu 24.04's minimum.
- **Disk SKU:** `Standard_LRS` avoids the policy-rejected `Premium_LRS`.

get public & private ip from inside the vm:

```bash
ip -br addr # private ip
curl -4 ifconfig.me # public ip
```

verify the connection from inside the gcp vm:

```bash
nc -vz -w 5 KODEBOX_PUBLIC_IP 6443
nc -vzu -w 5 KODEBOX_PUBLIC_IP 51820
```

setup the k3s agent:

```bash
curl -sfL https://get.k3s.io | \
  K3S_URL="https://35.219.164.170:6443" \
  K3S_TOKEN="<YOUR_K3S_TOKEN>" \
  INSTALL_K3S_VERSION="v1.37.2+k3s1" \
  INSTALL_K3S_EXEC="agent --node-ip 10.20.1.4 --node-external-ip 74.235.7.81 --node-label cloud=azure" \
  sh -
```

## port connections altogether (inbound rules)

**KodeBox (control plane)**

- TCP `6443` from AWS, Azure and GCP public IPs.
- UDP `51820` from AWS, Azure and GCP public IPs.

**AWS worker**

- UDP `51820` from Azure, GCP and KodeBox public IPs.

**Azure worker**

- UDP `51820` from AWS, GCP and KodeBox public IPs.

**GCP worker**

- UDP `51820` from AWS, Azure and KodeBox public IPs.

## starting everything together (the infra)

1. Start the AWS, Azure and GCP environments.
2. Create the three worker VMs.
3. Record their current public and private IPs.
4. Configure inbound TCP 6443 on KodeBox for all three workers.
5. Configure inbound UDP 51820 on KodeBox and all three workers, allowing the other participating nodes.
6. Verify connectivity to KodeBox on TCP 6443 from each worker.
7. Install the K3s agents and join all three workers.
8. Verify all four nodes are `Ready`.
9. Verify WireGuard peer handshakes.
10. Test actual cross-node pod-to-pod communication.

## provisioning worker VMs infra using terraform (architectural decision)

**things we'll provision:**

- aws: EC2, networking, security group, SSH
- azure: VM, VNet, subnet, NSG, public IP, NIC
- gcp: Compute Engine, firewall, networking

**Outputs**

- AWS worker public and private IPs
- Azure worker public and private IPs
- GCP worker public and private IPs
- SSH connection commands

**outside terraform:**

KodeBox control plane, K3s installation, worker joining, Kubernetes workloads and manual KodeBox firewall updates.

### decisions

file structure:

```bash
multi-cloud-k3s-infra/
│
├── versions.tf
├── providers.tf
├── variables.tf
├── aws.tf
├── azure.tf
├── gcp.tf
├── networking.tf
├── outputs.tf
├── terraform.tfvars.example
├── .gitignore
│
└── README.md
```

| File            | Responsibility                                   |
| --------------- | ------------------------------------------------ |
| `versions.tf`   | Terraform and provider version constraints       |
| `providers.tf`  | AWS, Azure and GCP provider configuration        |
| `variables.tf`  | Regions, VM sizes, SSH key paths, allowed SSH IP |
| `aws.tf`        | AWS worker infrastructure                        |
| `azure.tf`      | Azure worker infrastructure                      |
| `gcp.tf`        | GCP worker infrastructure                        |
| `networking.tf` | Cross-cloud WireGuard firewall rules             |
| `outputs.tf`    | Public IPs, private IPs and SSH commands         |

**networking decision:**

we need to open the UDP 51820 port on each worker to allow communication with the other two workers. but, instead of manually entering three public IPs into three different cloud firewalls, we can make Terraform handle that dependency.

- AWS security group receives the Azure and GCP public IPs.
- Azure NSG receives the AWS and GCP public IPs.
- GCP firewall rule receives the AWS and Azure public IPs.

Terraform can reference the public IP outputs of resources created by the other providers in the same configuration.

That means we can create all three environments in a single `terraform apply`.

**Expected provisioning workflow**

1. Terraform creates AWS, Azure and GCP networking resources.
2. Terraform provisions all three VMs and public IPs.
3. Terraform configures SSH and cross-cloud WireGuard firewall rules.
4. Terraform prints the public IPs, private IPs and SSH commands.
5. You manually update the KodeBox firewall with the three worker IPs.
6. You install K3s agents and join the workers to the cluster.

**Phase 1: AWS only**

- Implement AWS provider configuration.
- Create the EC2 instance and required networking resources.
- Configure SSH and the required security group rules.
- Run `terraform plan` and `terraform apply`.
- Verify SSH access and retrieve public/private IPs.

**Phase 2: Azure**

- Add Azure provider configuration.
- Implement VNet, subnet, NSG, public IP, NIC and VM.
- Configure the required inbound rules.
- Apply the changes.
- Verify SSH and IP addresses.

**Phase 3: GCP**

- Add GCP provider configuration.
- Implement Compute Engine, networking and firewall rules.
- Apply the changes.
- Verify SSH and IP addresses.

**Phase 4: Cross-cloud networking**

- Add the AWS-to-Azure, AWS-to-GCP and Azure-to-GCP WireGuard firewall rules.
- Verify the resulting firewall configuration.
- Export all infrastructure details.

# Terraform Multi-Cloud Reprovisioning Checklist

## 1. Start all environments

- [ ] Start the AWS lab environment.
- [ ] Start the Azure lab environment.
- [ ] Start the GCP lab environment.
- [ ] Start the KodeBox control plane server.
- [ ] Confirm all four environments are running.

## 2. Load cloud credentials

- [ ] Update `creds.sh` with the necessary credentials.
- [ ] Load credentials:

- [ ] Verify AWS authentication:

- [ ] Verify Azure authentication:

- [ ] Verify GCP authentication:

- [ ] Confirm the GCP project ID is set:

## 3. Collect fresh environment details

- [ ] Get the **KodeBox control plane's new public IP**.
- [ ] Get the **Azure resource group name** created by KodeKloud.
- [ ] Verify the AWS AMI ID is valid in the selected region.
- [ ] Check your current public IP for SSH access.
- [ ] Confirm all three SSH public key files exist.

## 4. Update `terraform.tfvars`

- [ ] Update `kodebox_public_ip`.
- [ ] Update `azure_resource_group_name`.
- [ ] Update `allowed_ssh_cidr` with your current public IP and `/32`.
- [ ] Verify AWS region, AMI ID and instance type.
- [ ] Verify Azure VM size and region.
- [ ] Verify GCP region, zone and machine type.

## 5. Pre-provisioning validation

- [ ] Confirm Terraform state is empty: `terraform state list`
- [ ] Confirm you're in the default workspace: `terraform workspace show`
- [ ] Format configuration: `terraform fmt -recursive`
- [ ] Validate configuration: `terraform validate`
- [ ] Generate execution plan: `terraform plan -out=tfplan` 
- [ ] Inspect the plan and confirm the expected AWS, Azure and GCP resources are being created.
- [ ] Confirm there are no unexpected deletions, replacements or modifications.

## 6. Provision

Only after all the above checks pass:

```bash
terraform apply tfplan
```

## testing the final connection b/w all connected nodes (before deploying the app)

```bash
root@controlplane:~# kubectl get nodes -o wide
NAME                    STATUS   ROLES           AGE     VERSION        INTERNAL-IP     EXTERNAL-IP      OS-IMAGE             KERNEL-VERSION             CONTAINER-RUNTIME
aws-worker              Ready    <none>          2m22s   v1.37.2+k3s1   172.31.44.119   3.85.113.231     Ubuntu 26.04.1 LTS   7.0.0-1018-aws (amd64)     containerd://2.3.7-k3s1
azure-worker            Ready    <none>          2m12s   v1.37.2+k3s1   10.20.1.4       172.191.91.6     Ubuntu 24.04.5 LTS   7.0.0-1020-azure (amd64)   containerd://2.3.7-k3s1
gcp-worker              Ready    <none>          2m7s    v1.37.2+k3s1   10.30.1.2       104.196.50.218   Ubuntu 24.04.5 LTS   7.0.0-1018-gcp (amd64)     containerd://2.3.7-k3s1
kodebox-control-plane   Ready    control-plane   2d23h   v1.37.2+k3s1   10.170.64.48    35.219.159.14    Ubuntu 24.04.5 LTS   7.0.0-1018-gcp (amd64)     containerd://2.3.7-k3s1
```

#### 1. wireguard connected peers

```bash
sudo apt update && sudo apt install wireguard-tools
sudo wg show
```

```bash
interface: flannel-wg
  public key: S2IGlCLdGizqKa0BYMzTfTJr87tpKjlIdK0T92aMvgY=
  private key: (hidden)
  listening port: 51820

peer: jOEXxPZycRbT2oOPH+cAiTy7+cene8w4nXuvsBMYTD8=
  endpoint: 104.196.50.218:51820
  allowed ips: 10.42.3.0/24
  latest handshake: 1 minute, 53 seconds ago
  transfer: 308 B received, 272 B sent
  persistent keepalive: every 25 seconds

peer: oO3pRDMjcHN0FanVi4H79WIEFn4BKA9saXKQ+mkKU2E=
  endpoint: 172.191.91.6:51820
  allowed ips: 10.42.2.0/24
  latest handshake: 1 minute, 57 seconds ago
  transfer: 180 B received, 400 B sent
  persistent keepalive: every 25 seconds

peer: qbA3m6qK9CJOx15rZz2W7URNDTwqjybtoToHhl1YWRI=
  endpoint: 3.85.113.231:51820
  allowed ips: 10.42.1.0/24
  latest handshake: 2 minutes, 8 seconds ago
  transfer: 180 B received, 432 B sent
  persistent keepalive: every 25 seconds
```

| Peer endpoint          | Worker | Latest handshake | Status    |
| ---------------------- | ------ | ---------------- | --------- |
| `104.196.50.218:51820` | GCP    | 1m 53s ago       | Connected |
| `172.191.91.6:51820`   | Azure  | 1m 57s ago       | Connected |
| `3.85.113.231:51820`   | AWS    | 2m 8s ago        | Connected |

All three peers also have transfer counters and persistent keepalive configured.

Most importantly, look at the allowed IPs:

| Worker | WireGuard allowed IP |
| ------ | -------------------- |
| AWS    | `10.42.1.0/24`       |
| Azure  | `10.42.2.0/24`       |
| GCP    | `10.42.3.0/24`       |

These correspond to the pod CIDRs assigned to the respective workers.

This is exactly the routing arrangement we want.

#### 2. no pod CIDRs overlap

| Node    | Pod CIDR       |
| ------- | -------------- |
| KodeBox | `10.42.0.0/24` |
| AWS     | `10.42.1.0/24` |
| Azure   | `10.42.2.0/24` |
| GCP     | `10.42.3.0/24` |

Each node has its own `/24` network. There are no overlapping pod CIDRs.

#### 3. **Kubernetes system pods**

```bash
root@controlplane:~# kubectl get pods -A -o wide
NAMESPACE     NAME                                      READY   STATUS      RESTARTS        AGE     IP           NODE                    NOMINATED NODE   READINESS GATES
kube-system   coredns-577d995dff-rm94k                  1/1     Running     6 (88m ago)     2d23h   10.42.0.40   kodebox-control-plane   <none>           <none>
kube-system   helm-install-gateway-api-crd-hc85n        0/1     Completed   7 (2d23h ago)   2d23h   <none>       kodebox-control-plane   <none>           <none>
kube-system   helm-install-traefik-7ccd4                0/1     Completed   8 (2d23h ago)   2d23h   <none>       kodebox-control-plane   <none>           <none>
kube-system   helm-install-traefik-crd-rjftp            0/1     Completed   7 (2d23h ago)   2d23h   <none>       kodebox-control-plane   <none>           <none>
kube-system   local-path-provisioner-56c6584955-glkhg   1/1     Running     16 (15h ago)    2d23h   10.42.0.43   kodebox-control-plane   <none>           <none>
kube-system   metrics-server-cd647cd56-4n9lw            0/1     Running     4 (15h ago)     2d1h    10.42.0.41   kodebox-control-plane   <none>           <none>
kube-system   svclb-traefik-a8176319-c9zf6              2/2     Running     0               2m18s   10.42.2.2    azure-worker            <none>           <none>
kube-system   svclb-traefik-a8176319-hpbzd              2/2     Running     12 (15h ago)    2d23h   10.42.0.42   kodebox-control-plane   <none>           <none>
kube-system   svclb-traefik-a8176319-k4prn              2/2     Running     0               2m14s   10.42.3.2    gcp-worker              <none>           <none>
kube-system   svclb-traefik-a8176319-rcvhg              2/2     Running     0               2m29s   10.42.1.2    aws-worker              <none>           <none>
kube-system   traefik-68df944ff7-cfvnb                  1/1     Running     6 (15h ago)     2d23h   10.42.0.44   kodebox-control-plane   <none>           <none>
```

Your output shows:

- CoreDNS running on KodeBox.
- Traefik running on KodeBox.
- Traefik load-balancer pods running on AWS, Azure and GCP.
- Local-path provisioner running on KodeBox.

#### Cross-Cloud Pod-to-Pod Connectivity Validation

Validate pod-to-pod communication across the multi-cloud K3s cluster using Flannel with the `wireguard-native` backend.

The goal was to establish that pods running on different cloud-provider nodes can communicate directly over their pod IP addresses, independently of the `kubectl exec` / `kubectl logs` issue.

Four persistent diagnostic pods were deployed, one on each node.

| Pod | Node | Pod IP |
|---|---|---|
| `nettest-controlplane` | `kodebox-control-plane` | `10.42.0.45` |
| `nettest-aws` | `aws-worker` | `10.42.1.3` |
| `nettest-azure` | `azure-worker` | `10.42.2.3` |
| `nettest-gcp` | `gcp-worker` | `10.42.3.3` |

All four pods were in `Running` state.

```bash
kubectl run nettest-aws \
  --image=busybox:1.36 \
  --restart=Never \
  --overrides='{"apiVersion":"v1","spec":{"nodeName":"aws-worker"}}' \
  -- sleep 36000

kubectl run nettest-azure \
  --image=busybox:1.36 \
  --restart=Never \
  --overrides='{"apiVersion":"v1","spec":{"nodeName":"azure-worker"}}' \
  -- sleep 36000

kubectl run nettest-gcp \
  --image=busybox:1.36 \
  --restart=Never \
  --overrides='{"apiVersion":"v1","spec":{"nodeName":"gcp-worker"}}' \
  -- sleep 36000
```

To test cross-node communication without depending on the failing `kubectl exec` tunnel, temporary BusyBox pods were scheduled directly onto specific nodes using `spec.nodeName`.

Example: AWS to Azure.

```bash
kubectl run test-aws-to-azure \
  --image=busybox:1.36 \
  --restart=Never \
  --overrides='{"apiVersion":"v1","spec":{"nodeName":"aws-worker"}}' \
  -- ping -c 5 -W 3 10.42.2.3
```

The pod ran the ping command locally. Its termination exit code was then checked:

```bash
kubectl get pod test-aws-to-azure \
  -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}{"\n"}'
```

An exit code of `0` confirmed successful ping execution.

#### results

| Source Node | Destination Node | Source Pod IP | Destination Pod IP | Result |
|---|---|---|---|---|
| AWS | Azure | `10.42.1.4` | `10.42.2.3` | PASS |
| AWS | GCP | `10.42.1.4` | `10.42.3.3` | PASS |
| AWS | KodeBox | `10.42.1.4` | `10.42.0.45` | PASS |
| Azure | AWS | `10.42.2.x` | `10.42.1.3` | PASS |
| GCP | Azure | `10.42.3.x` | `10.42.2.3` | PASS |

**Note:** The first Azure-to-AWS test targeted `10.42.1.4`, which belonged to a temporary AWS pod that had already completed. That test failed. Retesting against the persistent AWS pod at `10.42.1.3` succeeded. The failed initial test was therefore not evidence of a networking failure.

#### Important Findings

1. Cross-cloud pod-to-pod communication works across AWS, Azure, GCP and the KodeBox control-plane node.
2. Pods can communicate directly using their pod IP addresses across different node-level pod CIDRs.
3. The Flannel `wireguard-native` data plane is operational for the tested paths.
4. Successful connectivity was established without fixing the `kubectl exec` / `kubectl logs` issue.
5. The `kubectl exec` issue is a separate control-plane-to-kubelet/remotedialer connectivity problem. It does not prevent the tested pod-to-pod traffic.

### Conclusion

**Cross-cloud pod-to-pod connectivity has been successfully demonstrated.**

The K3s cluster can carry pod traffic between nodes running in different cloud environments using the WireGuard-backed Flannel overlay network.

This establishes the networking foundation required for the next demo stage: deploying a distributed application with replicas across AWS, Azure, GCP and KodeBox, and validating application-level communication through Kubernetes Services.

---

## app deployment & testing

Our Deployment will combine two different scheduling mechanisms:

| Mechanism                   | Responsibility                                 |
| --------------------------- | ---------------------------------------------- |
| `nodeSelector`              | Determines which nodes are eligible            |
| `topologySpreadConstraints` | Encourages balanced distribution across clouds |

```bash
    spec:
      nodeSelector:
        app-placement: "active" # Only schedule this application's pods on nodes that have the label app-placement=active.
      topologySpreadConstraints:
        - maxSkew: 1 # distribute replicas evenly (a difference of no more than one pod between the cloud domains)
          topologyKey: cloud # select eligible nodes by cloud label
          whenUnsatisfiable: ScheduleAnyway # a scheduling preference rather than a hard restriction
          labelSelector:
            matchLabels:
              app: multi-cloud-demo # which pods to consider for this topology
```

---

## app, deployment and scenarios

### 1. app

we identified pods & nodes from the env vars (got values via the deployment)

```js
const POD_NAME =
  process.env.POD_NAME || process.env.HOSTNAME || "local";

const POD_IP = process.env.POD_IP || "unknown";

const NODE_NAME = process.env.NODE_NAME || "local";
```

```yaml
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
```

This is the **Kubernetes Downward API**. The Downward API allows a container to receive information about its own pod from Kubernetes without needing to query the Kubernetes API server.

| Environment variable | Downward API field | What it gives us               |
| -------------------- | ------------------ | ------------------------------ |
| `POD_NAME`           | `metadata.name`    | Name of the current pod        |
| `POD_IP`             | `status.podIP`     | IP address assigned to the pod |
| `NODE_NAME`          | `spec.nodeName`    | Worker node hosting the pod    |

> That's what makes the application portable across our cloud infrastructure.

mapping a node name to the cloud provider:

```js
const cloudByNode = {
  "aws-worker": "aws",
  "azure-worker": "azure",
  "gcp-worker": "gcp",
};

// optional overriding
const CLOUD =
  process.env.CLOUD_NAME ||
  cloudByNode[NODE_NAME] ||
  "unknown";
```

This is **not reading Kubernetes node labels**.

It's simply a JavaScript object containing a manually defined mapping. that we see in the response:

- If the application is running on `aws-worker`, report `aws`.
- If it's running on `azure-worker`, report `azure`.
- If it's running on `gcp-worker`, report `gcp`.

The application gets the actual node name from this environment variable:

```js
const NODE_NAME = process.env.NODE_NAME || "local";
```

And Kubernetes provides that value through the Downward API in our Deployment:

```yaml
- name: NODE_NAME
  valueFrom:
    fieldRef:
      fieldPath: spec.nodeName
```

> example: So, if Kubernetes schedules a pod on `azure-worker`, the application receives: `NODE_NAME = "azure-worker"`  
>
> It then looks up that name in the JavaScript mapping.

important endpoint: `/api/info`

```js
app.get("/api/info", (req, res) => {
  res.set("Cache-Control", "no-store");

  res.json({
    status: "ok",
    request_id: crypto.randomUUID(),
    timestamp: new Date().toISOString(),
    application: "multi-cloud-demo",
    instance: {
      pod: POD_NAME,
      pod_ip: POD_IP,
      node: NODE_NAME,
      cloud: CLOUD
    }
  });
});
```

Every request returns:

- A unique request ID.
- A timestamp.
- The application name.
- The pod handling the request.
- The pod IP.
- The node hosting that pod.
- The cloud provider.

### 2. deployment

#### scheduling decision #1: `nodeSelector`

```bash
nodeSelector:
  app-placement: "active"
```

> kind of a replacement for taints and tolerations.

This is where we control which nodes are eligible to run our application aka ONLY THE WORKER NODES. Therefore, Kubernetes will only schedule our application on worker nodes with this label.

++Think of it as an eligibility filter.++

> `app-placement=active` **does not mean AWS, Azure or GCP. It only means that a node is eligible to run this application.**

why this decision?

This separation is a good design decision because we can change workload placement without changing the identity of the underlying infrastructure (the cloud labels basically).

#### scheduling decision #2: topology constraints (important):

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: cloud
    whenUnsatisfiable: ScheduleAnyway
    labelSelector:
      matchLabels:
        app: multi-cloud-demo
```

- `topologyKey: cloud`: This tells Kubernetes to group nodes into topology domains using their `cloud` label.
- `maxSkew: 1`: the maximum permitted difference in the number of matching pods between topology domains when the constraint is enforced.

> maxSkew (simplified):  
>
> The max allowed imbalance between groups.   
>
> If you've got pods spread across clouds, the difference between the busiest cloud and the emptiest one can't be more than 1 pod.   
>
> Example: 3 pods on AWS and 2 on GCP is fine (skew = 1). 4 on AWS and 2 on GCP breaks the rule (skew = 2).

- `whenUnsatisfiable: ScheduleAnyway` : If Kubernetes cannot satisfy the topology spread preference, it should still schedule the pod where it can. This is a *soft* scheduling constraint. Kubernetes tries to distribute the pods evenly, but it will not refuse scheduling just because the ideal distribution cannot be achieved.
  - if we had used `whenUnsatisfiable: DoNotSchedule`, it would become a hard constraint. Kubernetes would leave a pod Pending if placing it would violate the constraint.

> **Why did we choose ScheduleAnyway?**  
>
> For the initial multi-cloud deployment, we wanted Kubernetes to prefer an even distribution without making the application unnecessarily difficult to schedule.
>
> For example, if one cloud becomes unavailable, we want the remaining eligible clouds to be able to host replacement replicas.
>
> There is one subtlety: topology spread is a preference here, not a guarantee. It does not promise one pod per cloud.
>
> Also, `maxSkew` measures the difference between topology domains, not the maximum number of pods allowed on an individual node.

### 3. how this maps to the assignment

There were 4 core technical scenarios:

1. Deploy an application across the multi-cloud Kubernetes cluster.
2. Move the application between cloud providers by changing a node label.
3. Stop a worker VM, observe recovery on the remaining clouds, and measure how long it takes.
4. Explain the architecture and when a multi-cloud setup makes sense.

##### 2. Move the application between cloud providers by changing a node label (partially done)

We have built the mechanism, but all three workers currently have the same placement label:

```
aws-worker   app-placement=active
azure-worker app-placement=active
gcp-worker   app-placement=active
```

Therefore, all three are eligible.

To demonstrate the assignment's label-based placement objective, we need to change which nodes carry the `active` label.

###### example:

Imagine we want all three replicas to run on AWS. we'll keep the deployment unchanged, but we can configure the node labels so that only AWS is the eligible worker.

```bash
kubectl label node aws-worker app-placement=active --overwrite

kubectl label node azure-worker app-placement-
kubectl label node gcp-worker app-placement-
```

therefore, now only AWS has the label: `app-placement=active` and Kubernetes can schedule the three application replicas on AWS.

let's say we want to move the application to Azure. We can do a similar thing now:

```bash
kubectl label node aws-worker app-placement-

kubectl label node azure-worker app-placement=active --overwrite
```

the 2 labels that we have solve different problems.

- `cloud` tells us which cloud a node belongs to. It is an infrastructure identity.
- `app-placement` tells Kubernetes whether the node is eligible to host this particular application.

++**IMPORTANT:**++

Changing a node label does not automatically evict pods already running on that node. A `nodeSelector` is checked when Kubernetes schedules a pod. If a pod is already running, removing the matching label does not force that pod to move. 

A `kubectl rollout restart` of the deployment is needed here.

> If we were using node affinity instead of node selector, we could have used `requiredDuringSchedulingRequiredDuringExecution`, but that's still not released yet.

++**This is a good example of why we separated the cloud label from the placement label.** We can change placement without changing the actual cloud identity.++

##### 3. Stop a worker VM, observe recovery on the remaining clouds, and measure how long it takes.

|                                |                                                      |                                                                 |
| ------------------------------ | ---------------------------------------------------- | --------------------------------------------------------------- |
| Recover when a worker VM stops | Deployment/ReplicaSet and Kubernetes node controller | Manual pod replacement demonstrated; actual VM shutdown remains |
| Measure recovery duration      | Timestamped failure and readiness observations       | Not yet measured                                                |

Here's what happens behind the scenes:

1. We stop the Azure VM from its cloud provider console.
2. The K3s agent on that VM stops sending heartbeats to the control plane.
3. Kubernetes eventually marks the Azure node `NotReady` or `Unknown`.
4. The node controller applies an appropriate node taint, such as `node.kubernetes.io/unreachable`.
5. Kubernetes waits for the pod's toleration period to expire.
6. The unavailable pod is evicted.
7. The Deployment controller notices that we have fewer than three replicas.
8. Kubernetes creates a replacement pod.
9. The scheduler places that pod on an eligible, healthy worker, AWS or GCP.
10. The replacement pod starts and passes its readiness probe.

++some background info about the delay via tolerations:++

Kubernetes automatically adds these default tolerations to many pods:

```yaml
tolerations:
  - key: "node.kubernetes.io/not-ready"
    operator: "Exists"
    effect: "NoExecute"
    tolerationSeconds: 300

  - key: "node.kubernetes.io/unreachable"
    operator: "Exists"
    effect: "NoExecute"
    tolerationSeconds: 300
```

| Field                    | Meaning                                            |
| ------------------------ | -------------------------------------------------- |
| `not-ready`              | The node is reporting that it isn't ready          |
| `unreachable`            | The control plane cannot communicate with the node |
| `NoExecute`              | Pods that don't tolerate this taint can be evicted |
| `tolerationSeconds: 300` | The pod tolerates the taint for 300 seconds        |

++300 seconds:++ It means that once the relevant taint is applied to the node, the pod can remain associated with that node for up to five minutes before being evicted.

There are two separate delays:

- **Failure detection:** How long it takes Kubernetes to realise that the node is unreachable.
- **Pod eviction:** How long Kubernetes waits after applying the taint before evicting the pod.

++how can we make recovery process faster?++

We can explicitly override those default tolerations in our Deployment. for example:

```yaml
spec:
  template:
    spec:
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

Instead of tolerating an unreachable node for 300 seconds, our application pods tolerate it for 30 seconds.

Once the node receives the relevant taint, Kubernetes can evict the affected pod after that shorter period.

> One caveat: 30 seconds is not the total recovery time. Kubernetes still needs to detect the failure, evict the pod, schedule a replacement, pull the image if necessary, start the container and pass its readiness probe.

how do we measure the recovery time:

We'll record five timestamps.

| Timestamp | Event                                             |
| --------- | ------------------------------------------------- |
| T0        | We initiate the VM shutdown                       |
| T1        | Kubernetes marks the node `NotReady` or `Unknown` |
| T2        | The old pod is evicted                            |
| T3        | Replacement pod is scheduled and starts running   |
| T4        | Replacement pod becomes `Ready`                   |

**We will also record:**

- Failure detection time: T1 − T0
- Eviction time: T2 − T1
- Replacement time: T4 − T2

We can collect these timestamps from our Mac while the cluster is running.

++For the final test, I'd prefer a small timestamped monitoring script that polls the Kubernetes API and records each transition automatically. That will make our measurements more reliable and easier to present.++

for the demo, we should show 2 things separately:

1. **Replica recovery:** Kubernetes restores the desired count of three running, ready pods.
2. **Application availability:** The Service continues routing requests to healthy replicas while one worker is unavailable.

When you provision the infrastructure again, I'd do this in order:

1. **Deploy the application**

   Three replicas, one each on AWS, Azure and GCP. Confirm all are Ready.
2. **Configure the shorter tolerations**

   Set both `not-ready` and `unreachable` to 30 seconds. Apply the updated Deployment.
3. **Verify the effective configuration**

   Inspect the live pod tolerations and confirm the intended scheduling rules and node labels.
4. **Start monitoring**

   Start the timestamped monitoring script and capture the initial node and pod states.
5. **Stop one worker VM**

   I'd use Azure for the first experiment, assuming all three providers are available and the pods are distributed as expected.
6. **Observe recovery**

   Capture node failure detection, pod eviction, replacement scheduling and readiness.
7. **Calculate and document the result**

   Record the total recovery duration and the individual stages. Confirm that all three replicas are healthy across the two surviving clouds.

---

### recovery process timestamp monitoring script

1. **Pre-flight checks**

   Check `kubectl`, `jq`, the Deployment, the target node and the pod currently running on that node.
2. **Capture baseline**

   Record the initial pod names, node placement and ready replica count.
3. **Wait for your VM shutdown**

   You stop the VM in the cloud console and press Enter in the terminal. The script records T0.
4. **Monitor node failure**

   Detect when Kubernetes marks the node `NotReady` or `Unknown`. Record T1.
5. **Monitor pod eviction**

   Detect when the original pod disappears from the Kubernetes API. Record T2.
6. **Monitor replacement**

   Detect a new pod being scheduled on a surviving node. Record T3.
7. **Confirm recovery**

   Wait until the replacement is Ready and the Deployment has all three replicas Ready. Record T4.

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
    local label="$1"
    local timestamp
    local duration

    timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    duration="$(elapsed)"

    log "$label | Time: $timestamp | Elapsed: ${duration}s"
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
    log "ERROR: Target node is not Ready before the test."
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
    log "Distribute the replicas as intended before running this test."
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

    # ----------------------------------------------
    # Timeout protection
    # ----------------------------------------------

    if (( DURATION >= TIMEOUT_SECONDS )); then
        log "TIMEOUT: Recovery not completed within ${TIMEOUT_SECONDS}s."
        break
    fi

    # ----------------------------------------------
    # 1. Monitor node health
    # ----------------------------------------------

    CURRENT_NODE_STATUS=$(
        kubectl get node "$FAILED_NODE" -o json 2>/dev/null |
        jq -r '[.status.conditions[] | select(.type == "Ready") | .status][0] // "Unknown"' \
        || echo "Unknown"
    )

    if [[ "$CURRENT_NODE_STATUS" != "True" && "$NODE_FAILED" == false ]]; then
        NODE_FAILED=true
        mark "T1 - Node became $CURRENT_NODE_STATUS"
    fi

    # ----------------------------------------------
    # 2. Get current application pods
    # ----------------------------------------------

    CURRENT_PODS=$(kubectl get pods \
        -n "$NAMESPACE" \
        -l "$SELECTOR" \
        -o json)

    # ----------------------------------------------
    # 3. Detect original pod removal
    # ----------------------------------------------

    OLD_POD_EXISTS=$(jq -r --arg pod "$FAILED_POD" \
        'any(.items[]; .metadata.name == $pod)' \
        <<< "$CURRENT_PODS")

    if [[ "$OLD_POD_EXISTS" == false && "$OLD_POD_REMOVED" == false ]]; then
        OLD_POD_REMOVED=true
        mark "T2 - Original pod removed from Kubernetes API"
    fi

    # ----------------------------------------------
    # 4. Detect replacement scheduling
    # ----------------------------------------------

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

    # ----------------------------------------------
    # 5. Detect full application recovery
    # ----------------------------------------------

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

    # ----------------------------------------------
    # 6. Periodic progress update
    # ----------------------------------------------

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

pre-reqs:

```bash
kubectl get no -owide
jq --version
```

Run the monitor, passing the worker node you intend to stop:

```bash
./monitor-recovery.sh azure-worker
```

The script captures the baseline and then waits for you to stop the VM.

At that point:

1. Open the Azure console.
2. Initiate the VM shutdown.
3. Return to the KodeBox terminal.
4. Press Enter.

The script takes it from there.

---







Then reboot the control-plane VM during a window when you're comfortable with the cluster being temporarily unavailable:

```
reboot
```

After it comes back, verify:

```
systemctl status k3s.service --no-pager
systemctl status k3s-api-hairpin-rules.service --no-pager
```

```
iptables -t nat -L PREROUTING -n -v --line-numbers
iptables -t nat -L OUTPUT -n -v --line-numbers
```

And finally test:

```
curl -k --connect-timeout 5 https://10.43.0.1:443/version
```

We expect `401 Unauthorized`, not a timeout.

**Important:** a reboot test is still necessary. If the rules return at position 1 after reboot, we'll have validated the persistence mechanism under the current startup sequence. We should also verify that they remain there after kube-proxy has settled.






