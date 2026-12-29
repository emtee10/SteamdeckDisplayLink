# DisplayLink on SteamOS / Steam Deck

This repository contains an interactive Bash installer for building and installing the community-packaged EVDI kernel module and DisplayLink driver on SteamOS Neptune.

> **Caution:** This installer changes the SteamOS base system, installs packages from the Arch User Repository (AUR), and can load a third-party kernel module. Review the script and the build recipes before approving their use. There is no guarantee that a given EVDI release works with a particular SteamOS kernel.

## Compatibility

The script is intended for a SteamOS system running a Neptune kernel. It checks that:

- It is run as a regular user, not as root, and that SteamOS and Pacman utilities are present.
- The running kernel identifies a Neptune variant and its corresponding `linux-neptune-<variant>` package is installed.
- The installed kernel package owns the running kernel's module tree.
- The matching headers package has the same package version and its build tree reports the exact running kernel release.
- No conflicting DisplayLink/EVDI package, library, DKMS state, loaded module, or active service is detected.

These checks do **not** prove the driver is compatible or reliable. In particular, generic upstream support for a Linux major/minor version is not proof of compatibility with SteamOS's vendor-modified Neptune kernel. If you cannot find compatibility information you trust, do not approve the EVDI build.

## Before running

1. Read [DisplayLink.sh](./DisplayLink.sh) and this README.
2. Confirm you have a current SteamOS installation and understand how to recover or restore it if a package or driver causes problems.
3. Use an interactive terminal such as Konsole. The script reads approvals from `/dev/tty`; piping it directly into Bash is not recommended.
4. Ensure you have network access to clone the AUR recipes and download their sources, and that your account can use `sudo`.
5. Check that `$HOME/DisplayLink-install` does not already exist. The script deliberately stops rather than reusing or overwriting that directory.

Run the reviewed local script as your regular user:

```bash
git clone https://github.com/emtee10/SteamdeckDisplayLink.git
cd SteamdeckDisplayLink
less DisplayLink.sh
bash DisplayLink.sh
```

Do **not** run it with `sudo bash`; it must run as a regular user and invokes `sudo` only for privileged operations.

## What the installer does

The script runs as one interactive sequence:

1. Checks the SteamOS/Neptune environment, running kernel, installed kernel package, and package ownership of the kernel module tree.
2. Stops if it finds an existing DisplayLink/EVDI installation or an existing work directory.
3. Temporarily disables SteamOS read-only protection after the initial confirmation. An exit trap attempts to restore it and verifies `/usr` is read-only. This does not undo packages or other system changes.
4. Checks Pacman's keyring. If the trust-database check fails, it asks before initializing and populating the Arch Linux and Holo keys.
5. Uses the existing Pacman sync databases; it does **not** refresh them with `pacman -Sy`. If they cannot provide the `base-devel` group, the script stops and recommends updating SteamOS with its supported updater.
6. Lists missing build packages and asks before installing them. It then verifies that the installed kernel and headers package versions match and that the headers' build tree targets the exact running kernel.
7. Creates `$HOME/DisplayLink-install` to retain the cloned recipes and build files for troubleshooting.
8. Clones the EVDI AUR recipe, shows its package version and source, and provides upstream references for a manual compatibility check. After the user's approval, `makepkg -si` builds and installs it. The script checks DKMS status, module metadata, kernel `vermagic`, and a dry-run module dependency resolution before asking whether to load EVDI.
9. Shows recent kernel messages after loading EVDI and asks whether to proceed with DisplayLink.
10. Clones the DisplayLink AUR recipe, displays its full `PKGBUILD` and any `.install` scripts, and asks for review approval before running `makepkg -si`.
11. Verifies that EVDI is loaded and the DisplayLink package is installed. It asks before starting the service; starting it does not enable boot autostart.
12. Verifies the service is active, then separately asks whether to enable automatic startup. **Only approve autostart after testing your display.**
13. Reports the EVDI version, DKMS status, module state, service state, and boot-startup state. On successful completion, it asks whether to delete the work directory.

## Review the upstream and AUR sources

The AUR recipes are community-maintained build instructions, not official Arch or SteamOS repositories. Review each recipe before approving it, especially its package/install functions, dependencies, and any service or graphics configuration changes.

- [EVDI upstream project](https://github.com/DisplayLink/evdi)
- [EVDI release notes](https://github.com/DisplayLink/evdi/releases)
- [EVDI kernel-module documentation](https://github.com/DisplayLink/evdi/blob/main/module/README.md)
- [EVDI AUR recipe](https://aur.archlinux.org/packages/evdi-dkms)
- [DisplayLink AUR recipe](https://aur.archlinux.org/packages/displaylink)
- [Official DisplayLink downloads](https://www.synaptics.com/products/displaylink-graphics/downloads)
- [ArchWiki: partial upgrades are unsupported](https://wiki.archlinux.org/title/System_maintenance#Partial_upgrades_are_unsupported)

The installer cannot determine from source metadata alone whether the AUR recipe's EVDI version and patches support the exact SteamOS kernel. The later DKMS and `vermagic` checks confirm the build target, not runtime correctness.

## Important risks and limitations

- **Kernel module risk:** Loading EVDI inserts third-party code into the running kernel. A successful build or matching `vermagic` does not establish that it is safe, stable, or compatible with SteamOS-specific kernel changes.
- **AUR and upstream downloads:** The script downloads recipes and sources from third parties. Review the displayed recipes and upstream sources before approving them. `makepkg -si` still executes the reviewed recipe; it is not a sandbox.
- **SteamOS changes:** The script temporarily changes read-only state and installs packages into the base OS. SteamOS updates can replace system files or change the kernel, requiring compatibility review and a new module build. Read-only protection does not roll back installed packages.
- **Keyring changes:** If the keyring check fails, the script offers to initialize and populate it. Approve only if you understand the cause; declining stops the installer.
- **Package databases:** The installer intentionally avoids a standalone database refresh. If required metadata is unavailable, update SteamOS through its supported updater rather than running `pacman -Sy` by itself.
- **Partial completion:** If an error or a declined prompt stops the script, packages already installed and EVDI already loaded are not automatically removed. The work directory is retained on failure. If the process is forcibly killed or the device loses power, the exit trap may not run; check SteamOS read-only status before continuing.
- **No automatic rollback:** The script does not maintain an installation manifest or provide an uninstall/rollback operation. Do not remove files manually from system directories; inspect package ownership and Pacman's proposed changes first.
- **No automatic hardware validation:** An active service does not prove that the monitor works. Test the display, target resolution/refresh rate, and dock disconnect/reconnect behavior before enabling startup at boot or deciding that the installation is complete.

## After installation

Test the monitor while the service is running. If it works, test disconnect/reconnect and the display mode you need. The installer asks about autostart immediately after confirming the service is active, so answer **no** unless you have already completed those tests. If autostart is not enabled, the service will not be configured to start automatically at boot.

If the service fails, inspect its status and journal:

```bash
systemctl status displaylink.service --no-pager -l
journalctl -u displaylink.service -b --no-pager
```

For EVDI build failures, inspect the DKMS logs under `/var/lib/dkms/evdi/` and the retained build tree under `$HOME/DisplayLink-install/`.

## Maintenance and removal

After a SteamOS update, check the running kernel and whether the installed EVDI module is still built for it before relying on DisplayLink. Do not assume the previous module remains compatible.

There is no automated uninstall. Before removal, inspect the installed packages and dependencies with Pacman. If the service is enabled, disable and stop it through systemd; if EVDI is loaded, unload it only after confirming it is not in use. Then use Pacman to remove the packages and review its proposed transaction. Avoid manually deleting package-managed files.

## Project background

This project builds on the work in [cretudorin/SteamdeckDisplayLink](https://github.com/cretudorin/SteamdeckDisplayLink) and on guidance shared in a [Reddit discussion about DisplayLink on Steam Deck](https://www.reddit.com/r/steamdeck_linux/comments/u2jb9m/comment/mopur3p). This repository's script and behavior are documented above. Neither the earlier project nor the discussion is a compatibility guarantee or official support source.
