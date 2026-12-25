# Remote drive unlock over SSH

## Goal

A machine with an encrypted root can come back from a power cut while its owner is away. From another computer, run `ssh workstation-unlock` over a trusted network, type the disk passphrase and reconnect normally once boot completes. Keep local keyboard unlock available. No passphrase, disk key, VPN credential or client private key is stored for this feature.

Build one command for desktop and headless use. The desktop entry lives under Setup > Security > SSH. Leave the base install, normal SSH server, firewall and login policy alone. Additional data drives after boot are a separate problem.

## Prior work

[Discussion #18774](https://github.com/omacom/omarchy/discussions/18774) proposes SSH in the BusyBox initramfs. [PR #20638](https://github.com/omacom/omarchy/pull/20638) taught the splash to notice a volume another agent opened. Coordinate with the [Server proposal](https://github.com/omacom/omarchy/pull/17279) before adding installer integration. Its experimental command uses Dropbear. Compare its client key support and boot identity handling against TinySSH before settling on a single backend.

A working wired Limine installation exposed two pitfalls. An adapter called eno1 after boot was eth0 at the prompt. Also, the packaged TinySSH hook imports the ordinary OpenSSH host key if its own directory is missing. A separate alias alone cannot protect that private key.

## Delivery

1. Ship the shared wizard and CLI on a feature branch. Detect hand-built configurations without adopting them. Support a passphrase-unlocked LUKS root with the BusyBox encrypt hook, a wired adapter, reserved DHCP or static IPv4, and one explicitly enrolled Ed25519 client. Show status, export client settings, verify inputs and disable. Keep the first version experimental pending hardware tests.
2. Exercise both boot loaders on disposable encrypted guests. Test on physical hardware with local recovery available. Record the results and screenshots for a focused core PR. Avoid publishing addresses, real keys or passphrase input.
3. Add key management, network changes and explicit rotation with verified replacement pins. Offer guided adoption of manual setups only after comparing their effective hooks, keys and boot entries. Coordinate with Disk Lock before supporting TPM-backed roots. Evaluate Wi-Fi separately because it would put additional credentials in early boot.
4. Reuse the command in Server provisioning once the boot path is proven. Keep the installer independent of the desktop menu and give administrators a way to capture the public client record before reboot.

## Design constraints

- Install `mkinitcpio-netconf`, `mkinitcpio-tinyssh` and `mkinitcpio-utils` on demand. Replace only the single encrypt hook. Preserve splash, resume and snapshot hooks. Reject conflicting network hooks, key files and unsupported encryption paths before changing boot inputs.
- Match the wired interface by MAC in early userspace. Feed the resolved name and a bounded timeout directly to netconf in the image. This keeps boot networking out of the running system's kernel command line. Use `omarchy-boot-rebuild` for managed images. If kernel arguments become necessary, own a named `omarchy-boot-cmdline` group.
- Generate a persistent, dedicated boot identity before building. Fail the build if the key disappears. The boot key is on an unencrypted partition. Pinning helps authenticate the server over the network but cannot detect a thief who copied that key. Secure Boot authenticates signed images without keeping their contents secret.
- Display the fingerprint locally. Transfer only the alias, address and public host key over a trusted channel. Validate every field and render SSH directives locally. Refuse to silently replace pins or existing client aliases. A jump host is an optional client setting and must have its own trusted identity.
- Never assume the runtime firewall or VPN is present during boot. Restrict access upstream. Never grant a shell or forward a client agent. Old boot images can retain previous keys and access lists. Disabling the current configuration cannot revoke those copies.
- Restore previous inputs and rebuild on failure. If recovery fails, tell the user to stay booted and repair the images. Distinguish configuration checks from a successful connection and reboot.

## Release checks

- Exercise validation, cancellation, missing keys, duplicate setup, failure during rebuild and removal with isolated fixtures. Parse generated client settings with OpenSSH and check host key separation.
- Inspect each generated initramfs for the selected NIC driver and firmware, the restricted unlock shell, the expected public authorization and dedicated identity. Verify the normal SSH private key is absent. Check signed images and boot entries.
- Boot encrypted Limine and systemd-boot guests with a static address and reserved DHCP. Exercise a wrong passphrase, reconnect, local and remote unlock, an unplugged cable, missing DHCP, changed interface order, and refusal of the running server by the unlock alias. Confirm the listener goes away.
- Repeat after a kernel update, a snapshot boot and disable. Verify boot key stability and test the recovery path from the console. Do not advertise support for combinations lacking evidence.

## Encrypted VM results, 2026-12-24

Tested x86 QEMU/KVM guests with OVMF, Limine 12.11.3 and systemd-boot 262.2. Each boot used a disposable copy of a real LUKS2 disk with a Btrfs root and a read-only snapshot. The minimal guest init checked the root mount, the LUKS2 mapping and the absence of boot SSH processes and port 22 listeners before starting OpenSSH with a different key. A closed SSH connection alone does not establish that the guest booted.

The host command ran in a mount namespace with simulated device discovery, package installation and boot image publication. The build used real mkinitcpio hooks, the repository's splash and snapshot scripts, and a VM graphics driver in place of host GPU detection. The test booted unsigned UKIs from disposable EFI partitions. OpenSSH used the imported client record with the destination redirected to a loopback-only QEMU port.

| Check | Limine | systemd-boot |
| --- | --- | --- |
| Remote unlock over static IPv4 and DHCP with the expected lease | Passed | Passed |
| Selected adapter moved from the first to the second NIC | Passed | Passed |
| Console fallback without DHCP or with an unexpected lease | Passed | Passed |
| Graphical unlock by keyboard and over SSH | Passed | Passed |
| An SSH command request reaches only the passphrase prompt | Passed | Passed |
| Local unlock while an SSH prompt was open | Passed after fix | Passed after fix |
| Unlock alias rejects the running OpenSSH server | Passed | Passed |
| Same pin after rebuilding and booting a second kernel | Passed | Passed |
| Remote unlock of a read-only snapshot with a writable overlay | Passed | Passed |
| Local unlock after disabling, with no boot SSH key or listener | Passed | Passed |

The clients also exercised a rejected Ed25519 key, a wrong disk passphrase, retry in the same session and reconnect. Removing the NIC or bringing the virtual link down still allowed console unlock. The kernels were linux-omarchy 7.3.10-6 and linux-lts 6.18.66-1.

**Session cleanup.** With mkinitcpio-tinyssh 0.0.5-2, leave an authenticated SSH prompt waiting and unlock locally. The packaged hook tries to unmount a busy devpts and stops only the listener. The managed runtime hook now binds only the expected address, stops the listener, closes remaining TinySSH sessions and then unmounts devpts. The graphical keyboard test on Limine closed three waiting sessions. The focused shell test exercises an open connection in private network and PID namespaces.

## Full Omarchy installation with systemd-boot, 2026-12-24

Used a disposable overlay on the checksum-verified Omarchy 4.6.2 x86 desktop image from the project's CI workflow. Bootstrapped with the published kernel and initrd, enrolled a temporary LUKS passphrase and disabled Passwordless Login. All unlock tests then booted from the guest's EFI partition through OVMF and systemd-boot 262.2. The branch commands and English catalog were staged in the VM. The actual package helper installed the signed Arch dependencies from the guest's local cache, and Omarchy rebuilt and published its own boot images.

**Exit status.** Reproduced SSH status 1 after a successful console unlock. The restricted shell in mkinitcpio-utils 0.0.6-1 returned the status of stopping Plymouth and could also report success when cryptsetup exhausted its attempts. A final build hook now installs a restricted shell in the image that returns the cryptsetup result independently of cleanup. An SSH success means the drive opened. Check the running system separately for boot completion.

| Test | Observed result |
| --- | --- |
| Static IPv4, console prompt, three wrong passphrases | SSH returned 2. The disk stayed locked and accepted a new connection. |
| Reconnect, one wrong passphrase followed by the right one | SSH returned 0 and Hyprland started. |
| Upgrade linux-omarchy from 7.3.10-5 to 7.3.10-6 with pacman | The new graphical boot accepted the original pin and returned 0. The desktop ran the upgraded kernel. |
| Keyboard unlock with an SSH command request waiting at the prompt | The command did not run. SSH disconnected with 255 and the desktop started. |
| Disable and reboot | The active image contained the local encrypt hook and no TinySSH keys or restricted shell. Only local unlock was available. |
| Re-enable through the terminal wizard with DHCP | The new pin authenticated the boot server, SSH returned 0 and the desktop started with no failed system units. |

After unlock, the guest mounted its Btrfs root through LUKS2. Only OpenSSH listened on port 22 and the boot alias rejected its identity.

## Full Omarchy installation with Limine, 2026-12-24

Used a fresh overlay on the same Omarchy 4.6.2 x86 desktop image. It ships with systemd-boot, so the test replaced it with `omarchy-boot`, Limine 12.11.3, `limine-mkinitcpio-hook` 1.41.0 and `limine-snapper-sync` 1.33.1 in the guest. This exercised an installed desktop without running the ISO installer. After `omarchy-boot-rebuild`, OVMF started Limine from the guest's EFI partition for every test. Keyboard unlock worked at the graphical prompt before enabling remote unlock.

| Test | Observed result |
| --- | --- |
| Set up reserved DHCP through the terminal wizard | The active image matched the hash in the Limine entry and contained the dedicated boot key and authorized client. It contained neither the OpenSSH host key nor the passwordless disk key. |
| Connect with an unauthorized key, then try three wrong passphrases with the enrolled key | The unauthorized key reached no prompt. The three failures returned SSH status 2 and left the disk locked. |
| Reconnect and enter a wrong passphrase followed by the right one | SSH returned 0. Hyprland started and the boot alias rejected the running OpenSSH server. |
| Take a Snapper snapshot and upgrade linux-omarchy from 7.3.10-5 to 7.3.10-6 with pacman | The rebuilt image accepted the original pin. SSH returned 0 and the desktop ran the new kernel. |
| Disable remote unlock and boot the default entry | The rebuilt image contained the local encrypt hook and no TinySSH keys or restricted shell. Boot SSH was unreachable and keyboard unlock worked. |
| Select the pre-upgrade snapshot in Limine after disabling | The old pin and client key still worked. The disk passphrase was still required. SSH returned 0 and Hyprland started on the old kernel with the snapshot mounted under a writable overlay. |
| Re-enable on the default entry with static IPv4 | The old pin failed before the passphrase prompt. The new pin worked, SSH returned 0 and the desktop started. |
| Unlock at the keyboard with an SSH command waiting | SSH showed only the passphrase prompt and disconnected with status 255. Only OpenSSH listened on port 22 after boot. |
| Disconnect the virtual Ethernet link at the Limine menu | Boot SSH timed out. Keyboard unlock reached Hyprland before the link was restored. |

**Snapshot caveat.** Both the remotely unlocked snapshot and a second snapshot taken and booted with remote unlock disabled reached the desktop with a failed `systemd-remount-fs.service`. OverlayFS rejected reconfiguration of the root mount. The default entry booted without failed units. Neither snapshot was restored.

## Secure Boot with systemd-boot, 2026-12-24

Used the checksum-verified Omarchy 4.6.3 x86 desktop image in a disposable QEMU/KVM guest with OVMF, a private firmware variable store, a virtual TPM 2.0 and an emulated IOMMU. The guest used a LUKS2 passphrase with Passwordless Login disabled. Staged the branch commands and English catalog, installed the previous signed linux-omarchy 7.3.10-5 to allow an upgrade test and enabled Secure Boot with `omarchy-boot-secure enable --yes` in Setup Mode.

**Enforcement.** Set the unsigned systemd-boot binary as the one-time firmware boot target. OVMF rejected it with access denied and started Omarchy's signed systemd-boot 262.2. Keyboard unlock reached Hyprland. All 14 checks in `omarchy-boot-secure status` passed, including `SecureBoot=1`, `SetupMode=0`, kernel integrity lockdown, TPM 2.0 and all six DMA groups.

**Image checks.** The Type 1 entry uses a signed kernel and a separate initramfs. Ran `omarchy-boot-sync verify`, compared the active initramfs byte for byte with its boot store copy and extracted it to check the dedicated TinySSH identity, authorized key and restricted shell. The normal OpenSSH private key and passwordless disk key were absent. This comparison checks what Omarchy published. The firmware signature does not cover the separate initramfs.

| Test | Observed result |
| --- | --- |
| Reserved DHCP, unauthorized key, then three wrong passphrases with the authorized key | SSH rejected the unauthorized key before the prompt. The three failures returned status 2. |
| Reconnect, enter a wrong passphrase and retry successfully | SSH returned 0. The desktop started, all 14 checks passed and the boot alias rejected the running OpenSSH server. |
| Take a Snapper snapshot and upgrade to linux-omarchy 7.3.10-6 through pacman | The client record stayed identical. The new kernel booted with the original pin, SSH returned 0 and all 14 checks passed. |
| Unlock locally with a remote command waiting at the SSH prompt | SSH disconnected with status 255. Only OpenSSH listened on port 22 after boot. |
| Disable remote unlock and boot the default entry | The active initramfs had the local encrypt hook and no TinySSH keys or restricted shell. Boot SSH timed out. Keyboard unlock reached the desktop. |
| Boot Omarchy (previous) after disabling | The old pin and client key still worked with the disk passphrase. The guest booted 7.3.10-6 on the live root with remote unlock disabled in its settings. |
| Boot the pre-upgrade snapshot after disabling | The original pin still worked with the disk passphrase. The guest booted 7.3.10-5 on the snapshot overlay. |
| Re-enable with static IPv4 on the default entry | The old pin failed before the prompt. The new pin worked, SSH returned 0 and all 14 checks passed. |

Both retained entries passed all 14 Secure Boot checks and reached Hyprland. Only the snapshot showed the same `systemd-remount-fs.service` failure seen on Limine. Disabling the default entry does not revoke access to either retained image.

Still to test are physical Ethernet and a real jump host.
