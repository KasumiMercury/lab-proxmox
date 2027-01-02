# test

Ubuntu cloud-init test VM (`test-vm`) on `hod` for verifying Terraform and Ansible changes.

## Commands

Run from the repository root (or without the `test:` prefix from this directory). Common Terraform and Ansible tasks (`plan`, `apply`, `ans:inventory`, `ans:ping`, `ans:hostvars-secrets`, `output`, `passwords`, `destroy`) follow [workflow and task naming](../../../README.md#workflow-and-task-naming):

```bash
task test:deploy                         # test:apply, then test:ans:run
task test:ans:run                        # runs ansible/playbooks/setup.yml (role baseline)
```

## VM details

Defined in `test.auto.tfvars`:

- VM: `test-vm` (VMID 910) on `hod`, cloned from `noble-template`, `cloudinit_storage = "strix0"`, 2 vCPUs (`host`), 4096 MB RAM, 32 GB disk (`local-lvm`), `vmbr100` (untagged).
- Provisioned with the default playbook `ansible/playbooks/setup.yml` (`baseline` role; see [ansible/README.md](../../../ansible/README.md#playbooks)).

## Caveats

- `power_state` is set to `"stopped"` in `test.auto.tfvars` because `hod` has little memory to spare. Start the VM by hand or temporarily set `power_state = "running"` when testing (note that `task test:apply` enforces `power_state`).
- `cloudinit_vendor_snippet` is commented out in `test.auto.tfvars`. Uncomment it only when testing password-based SSH (`ANSIBLE_USE_PASSWORDS=true`), after uploading the snippet with `task pve:snippet` (see [cloud-init snippets](../../../ansible/environments/pve/README.md#cloud-init-snippets)).
