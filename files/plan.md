## 1. Set up the KodeBox control plane

- [x] Ubuntu 24.04 VM running.
- [x] K3s server installed.
- [x] Node named kodebox-control-plane.
- [x] Public and private IPs configured.
- [x] Flannel configured with wireguard-native.
- [x] Node labelled cloud=kodebox.

## 2. Connect the three worker nodes

- [x] AWS worker.
- [x] Azure worker.
- [x] Google Cloud worker.
- [ ] Join all three to the KodeBox control plane.
- [ ] Apply cloud-specific labels.

## 3. Deploy the application

- [ ] Deploy a small web application.
- [ ] Configure replicas to spread across cloud nodes.
- [ ] Demonstrate moving workloads between clouds using labels.

## 4. Test failure recovery

- [ ] Stop one worker VM.
- [ ] Observe what happens to its pods.
- [ ] Verify recovery on remaining nodes.
- [ ] Record recovery time.

## 5. Prepare the assignment submission

- [ ] Document architecture and troubleshooting.
- [ ] Prepare commands and configuration files.
- [ ] Record the demonstration video.
- [ ] Document time taken and lessons learned.
- [ ] Clean up cloud resources.