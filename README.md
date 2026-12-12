# PlayBook Root

Self-contained Linux tooling for rooting a BlackBerry PlayBook and installing
unsigned BARs.

`scripts/root-playbook.sh` automates the Linux procedure built around Psyden's
`2.1.0.1917` **ROOT V1.4** image and the `bb10mt` flash tool. It downloads and
checksums every artifact, flashes the official image and the root image, runs the
root setup, installs an SSH key, and hardens the result.

Rooting is currently the only way to install a freshly built BAR.

> **AI agents:** follow [AGENTS.md](AGENTS.md) for the executable runbook,
> safety checks, and completion criteria.

> **Read this first**
>
> - **Charge the PlayBook before you start.** Use the wall charger until the
>   battery is full. A computer's USB port cannot supply enough power to charge
>   the tablet while it is on, and a tablet that dies during a flash can be left
>   unusable. Do not root a partially charged device.
> - **Both flashes erase the tablet.** Photos, apps, and settings are lost.
> - **The root is tethered.** Development Mode turns itself off on every reboot,
>   so the root must be re-armed after each restart.
> - The unhardened root image opens an **unauthenticated root shell on port
>   9090** and permits password/empty-password root SSH. Run the `harden` step.
> - Rooting is **Linux x86_64 only**; `bb10mt` is a Linux binary.
> - This is a community procedure from the
>   [blackberry-afterlife](https://github.com/veerman/blackberry-afterlife/tree/main/playbook)
>   project, not a BlackBerry-supported one.

## Requirements

- Linux x86_64 with `curl`, `unzip`, `python3`, `openssl`, and `openssh-client`.
- `liblzo2` and `libusb` (for example `sudo apt install liblzo2-2 libusb-1.0-0`).
- `libfuse2` (for example `sudo apt install libfuse2`).
- About 5 GB of free disk space; the two images plus the split image need
  roughly 3.5 GB.
- A **fully charged PlayBook**. Charge it with the wall charger first; USB power
  from the computer is not enough to charge it while it is on.
- A USB data cable connected directly to the PlayBook (no hub).
- A udev rule for BlackBerry's USB vendor ID so the tablet is reachable without
  `sudo`:

  ```bash
  sudo tee /etc/udev/rules.d/51-blackberry.rules >/dev/null <<'EOF'
  SUBSYSTEM=="usb", ATTR{idVendor}=="0fca", MODE="0660", TAG+="uaccess"
  EOF
  sudo udevadm control --reload-rules
  sudo udevadm trigger
  ```

Run `./scripts/root-playbook.sh check` to verify the host dependencies, free
space, and libraries.

## Guided procedure

Start with the PlayBook **fully charged from its wall charger**. PC USB power is
not enough to charge it while it is on, so do not begin with a low battery. Keep
the tablet plugged into the charger until you are ready to put it into bootrom
mode.

```bash
# Verify host dependencies and disk space
./scripts/root-playbook.sh check

# Download and MD5/SHA256-verify both images, bb10mt, and Psyden's scripts
./scripts/root-playbook.sh download

# Check image checksums, USB visibility, and bootrom access
./scripts/root-playbook.sh check-device

# Flash the official 2.1.0.1917 image (recommended clean base)
./scripts/root-playbook.sh flash-official

# Power off again, then re-check bootrom access
./scripts/root-playbook.sh check-device

# Split and flash Psyden's ROOT V1.4 image
./scripts/root-playbook.sh flash-root
```

`check-device` runs before each flash. It verifies the image checksums, looks for
BlackBerry's USB vendor ID, and runs a read-only `bb10mt info` probe. The tablet
must already be fully charged, then **unplugged and fully powered off** before it
starts; plug the USB cable back in while it is still off. If the probe succeeds,
the tablet is in bootrom mode and ready to flash.

Every flash command also waits for the tablet in bootrom mode and writes the
image automatically once the tablet is detected. Flashing the official image
reboots to the setup screen; the root image boots to the home screen.

Then, on the tablet:

1. Complete the setup screens.
2. **Settings → Security → Development Mode**: ON (set a device password).
3. **Settings → Storage & Sharing → USB Connections**: **Connect to Mac**.
4. Connect the USB cable. If the host shows a CD-ROM device, run
   `eject /dev/sr0`.

Finally, from the host:

```bash
./scripts/root-playbook.sh root --device-password '<password>'
./scripts/root-playbook.sh ssh-key
./scripts/root-playbook.sh harden
```

`root` runs `PlayBook-root-setup-V3.py` over the USB network
(`169.254.0.1`). `ssh-key` creates a 4096-bit RSA key (exponent 3, no comment)
that fits the PlayBook's 720-byte upload limit, installs it through the
temporary `qconn:9090` door, and tests key-based SSH. `harden` then disables
that door, switches SSH to key-only, and fixes the root kit's permissions.

Or run the whole sequence interactively:

```bash
./scripts/root-playbook.sh all
```

Use `--skip-official` to skip the clean base flash, `--device-ip` to use Wi-Fi
instead of USB, and `-y` to skip the `ERASE` confirmations (scripts/CI only).
Add `--dry-run` to print every download, split, flash, root, and hardening
action without touching the tablet.

## Command reference

| Command | What it does |
| --- | --- |
| `check` | Verify host dependencies and free disk space |
| `check-device` | Verify image checksums, USB visibility, and bootrom access before flashing (alias: `device-check`) |
| `download` | Download and checksum-verify images, tools, and root scripts |
| `status` | Show which artifacts are present and whether checksums still match |
| `info` | Run `bb10mt info` (device must be in bootrom/off state) |
| `split` | Split the ROOT V1.4 `.EXE` into a flashable `.signed` image |
| `flash-official` | Flash the official `2.1.0.1917` image |
| `flash-root` | Split (if needed) and flash Psyden's ROOT V1.4 image |
| `root` | Run `PlayBook-root-setup-V3.py` (Development Mode must be on) |
| `ssh-key` | Generate and install a 4096-bit RSA key via qconn, then test SSH |
| `harden` | Disable qconn:9090, lock down sshd, fix root-kit permissions |
| `install` | Install an unsigned BAR via the Development Mode web installer |
| `keep-awake` | Disable PlayBook display dimming and standby timeouts via QNX PPS |
| `restore-display` | Restore the PlayBook's default display timeouts |
| `all` | Guided: download, flash, root, install key, harden |

Useful options:

| Option | Effect |
| --- | --- |
| `--device-ip <ip>` | PlayBook IP (default `169.254.0.1` over USB) |
| `--device-password <pw>` | Device password/PIN (or `PLAYBOOK_DEVICE_PASSWORD`) |
| `--ssh-key <file>` | Private key to create/use |
| `--bar <file>` | BAR to install (required for `install`, or set `PLAYBOOK_BAR`) |
| `--skip-official` | With `all`, skip the official firmware flash |
| `--tools-only` | With `download`, skip the two firmware images |
| `--dry-run` | Print destructive/device actions instead of running them |
| `-y`, `--yes` | Skip the `ERASE` confirmation prompts |

## After every reboot

Development Mode is off, so SSH and the app installer are unreachable. On the
tablet, turn Development Mode back on, then re-arm the root:

```bash
./scripts/root-playbook.sh root --device-password '<password>'
./scripts/root-playbook.sh ssh-key    # only needed if the key is not present
./scripts/root-playbook.sh keep-awake # keep the desk-clock screen lit
```

The `harden` changes persist in `/accounts/devuser`; re-running `root` restores
the hardened files, so the port-9090 door stays closed.

## Keeping the screen awake

Android wake locks only control the Android runtime. On the PlayBook the
backlight and standby timers live in QNX, so an app can be "awake" while the
display still dims and sleeps. `keep-awake` writes the QNX PPS display object
directly, which is the reliable fix on rooted hardware:

```bash
./scripts/root-playbook.sh keep-awake
```

It disables automatic dimming and sets the battery and charger backlight/standby
timeouts to `2147483647` seconds (the maximum `power_brain` accepts, about 68
years). SSH/root must already be working. Undo it at any time with:

```bash
./scripts/root-playbook.sh restore-display
```

The values take effect immediately. They are not guaranteed to survive a
reboot, and the root itself is tethered, so re-run `keep-awake` after each
reboot (or after re-running `root`).

## Downloaded artifacts

Everything lands in `build/playbook-root/` (gitignored):

| Path | Contents |
| --- | --- |
| `firmware/` | Official `.signed` image and ROOT V1.4 `.EXE` |
| `split/` | Extracted flashable root `.signed` image |
| `tools/` | `bb10mt`, `loaders.dat`, `bb10mt.ini`, and `liblzo2.so`/`libusb-1.0.so` shims |
| `psyden/` | `PlayBook-root-setup-V3.py`, `BerryShell-V2.py`, `QCL.py` |
| `ssh/` | Generated `playbook_rsa` key, public key, and SSH config |
| `device-backup/` | Original root-kit files before hardening |

Use `./scripts/root-playbook.sh status` to see what is present and whether the
image checksums still match. Override locations with `PLAYBOOK_ROOT_DIR` or
`--root-dir`, and reuse local images with `PLAYBOOK_OFFICIAL_IMAGE`,
`PLAYBOOK_ROOT_IMAGE`, `PLAYBOOK_BB10MT_ZIP`, or `PLAYBOOK_BB10MT`.

## Verified artifacts

| Artifact | Checksum |
| --- | --- |
| Official `PlayBook_2.1.0.1917_R1315.signed` | MD5 `794ec09697a45379711cd82e01682a0c` |
| ROOT V1.4 `PlayBook_2.1.0.1917_ROOT_V1.4.EXE` | MD5 `1897c3fa211bcef627c5afe65b72303a` |
| `v3root.zip` (`bb10mt` 0.6) | SHA-256 `12752292724509474d3991af666c327050b246ca3a19cd1156286bf8c70fbae8` |
| Split root image `PlayBook_2.1.0.1917_ROOT_V1.4.0.signed` | 1,152,385,064 bytes |

## Installing a BAR

With the tablet rooted and Development Mode on, install any unsigned BAR:

```bash
./scripts/root-playbook.sh install \
  --bar /path/to/app.bar \
  --device-password '<password>'
```

`--bar` is required (or set `PLAYBOOK_BAR`). The install goes through
`scripts/install-bar.py`, which talks to the Development Mode web installer
(`appInstaller.cgi`) with the legacy TLS settings the tablet needs. The tablet
may show a password prompt that must be accepted.

## Attribution

Built with assistance from [OpenCode AI](https://opencode.ai).

## License

MIT — see [LICENSE](LICENSE).
