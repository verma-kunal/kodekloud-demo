# Submission Notes

## Time Taken

The project took approximately **[6-8 hours]** to complete, including infrastructure provisioning, cluster configuration, application deployment, testing and troubleshooting issues.

## Issues Encountered

The main challenges were around networking and API connectivity between the KodeBox control plane and the cloud workers. I encountered public-IP hairpin routing issues, K3s API endpoint discovery problems affecting reverse tunnels, and Metrics Server connectivity issues with the kubelet. I also had to account for resource and permission restrictions in the Azure playground.

The detailed troubleshooting notes are documented in [`assets/files/issues.md`](assets/files/issues.md).

## What I Would Improve with More Time

With more time, I would:

- Explore a highly available control-plane setup, 
- Improve the automation of cluster provisioning and configuration, 
- Extend the failure testing to cover additional network and cloud-level failure scenarios, and
- Improve the overall demo and video explanation side of things.