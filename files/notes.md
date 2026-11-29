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

    ```bash
    source ./creds.sh
    ```

- [ ] Verify AWS authentication:

    ```bash
    aws sts get-caller-identity
    ```

- [ ] Verify Azure authentication:

    ```bash
    az account show
    ```

- [ ] Verify GCP authentication:

    ```bash
    gcloud auth list
    ```

- [ ] Confirm the GCP project ID is set:

    ```bash
    echo "$TF_VAR_gcp_project_id"
    ```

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