# AGENTS.md — PlayBook rooting runbook

This file is for an AI agent operating this repository on behalf of a user. Read
it completely before running anything. The goal is a rooted BlackBerry PlayBook
that accepts unsigned BARs, with SSH key login working and the temporary
unauthenticated root door closed.

Follow the repository scripts. Do not invent alternate flash commands or edit
the downloaded images.

## Hard requirements and stop conditions

Do not start until all of these are true:

- The host is Linux x86_64. `bb10mt` is an x86_64 Linux binary; macOS, Windows,
  and ARM hosts are unsupported.
- The user has a USB **data** cable connected directly to the PlayBook, with no
  hub.
- The PlayBook is **fully charged from its wall charger**. PC USB power cannot
  charge the tablet while it is on. A tablet that loses power during a flash can
  be left unusable. If the user has not confirmed a full charge, stop and have
  them charge it before continuing.
- The user understands that **both firmware flashes erase the tablet**. Photos,
  apps, accounts, and settings will be lost.
- The user understands that the root is **tethered**. Development Mode turns off
  after every reboot, and the root must be re-armed after each restart.
- The user can physically press the PlayBook power button and complete on-device
  setup screens while you work.
- The user has the device password ready, or will enter it themselves.

Stop and ask the user if any of these are false. Never use `-y`/`--yes` to skip
the `ERASE` prompt unless the user has explicitly authorized that exact flash.

## What the procedure does

The scripts download and checksum-verify these artifacts, then use `bb10mt`:

| Artifact | Expected value |
| --- | --- |
| Official `PlayBook_2.1.0.1917_R1315.signed` | MD5 `794ec09697a45379711cd82e01682a0c` |
| ROOT V1.4 `PlayBook_2.1.0.1917_ROOT_V1.4.EXE` | MD5 `1897c3fa211bcef627c5afe65b72303a` |
| `v3root.zip` (`bb10mt` 0.6) | SHA-256 `12752292724509474d3991af666c327050b246ca3a19cd1156286bf8c70fbae8` |
| Split root image | `1,152,385,064` bytes |

The sequence is:

1. Flash the official 2.1.0.1917 image for a clean base.
2. Flash Psyden's ROOT V1.4 image.
3. Enable Development Mode and run the root setup over USB.
4. Install an SSH key through the temporary `qconn:9090` door.
5. Harden the image: close `qconn:9090`, require key-only SSH, fix permissions.

## Preflight

Run these from the repository root:

```bash
uname -s
uname -m
./scripts/root-playbook.sh check
```

`check` is host-only. It does not verify the tablet or its battery. Continue only
if the host is Linux x86_64 and `check` passes. If a dependency is missing, ask
the user before installing system packages or changing udev rules. If it warns
about the BlackBerry udev rule, add the `0fca` rule from the README and reload
udev before connecting the tablet.

Download and verify the artifacts. This is a multi-gigabyte download; allow a
long time and use a long or background command timeout:

```bash
./scripts/root-playbook.sh download
./scripts/root-playbook.sh status
```

Confirm `status` shows the official image and root image as present with matching
MD5 values. Do not flash an image whose checksum does not match.

## Rooting sequence

Prefer the step-by-step commands over `all`. `all` is interactive and harder to
observe; use it only with a human present to answer its prompts.

### 1. Verify bootrom access before every flash

Tell the user:

1. The PlayBook must be fully charged.
2. Unplug the USB cable.
3. Hold the power button until the tablet is completely off.
4. Leave it unplugged and powered off.
5. Start `check-device` now; plug the USB cable back in only while it is still
   off.

Then run:

```bash
./scripts/root-playbook.sh check-device
```

`check-device` verifies image checksums, looks for USB vendor `0fca`, and runs a
read-only `bb10mt info` probe with a 120-second timeout. If it times out or
fails, do not flash. Re-check the cable, the power state, and the USB port, then
repeat the physical steps.

### 2. Flash the official image

With the tablet still off and unplugged, run:

```bash
./scripts/root-playbook.sh flash-official
```

The script asks the user to type `ERASE`. Relay that prompt exactly. After the
flash, wait for the tablet to boot to the language/setup screen. Completing setup
is not required before the root flash, but do not start the next flash while the
tablet is booted.

### 3. Flash the root image

Power the tablet off again, unplug it, and run:

```bash
./scripts/root-playbook.sh flash-root
```

The script splits the ROOT V1.4 `.EXE` first if needed, then prompts for `ERASE`.
After the flash, the tablet should boot straight to the home screen; this can
take a few minutes. A `Signature send error` during the ROOT image is expected by
the script, but do not call the flash successful from the log alone. Confirm the
tablet boots and the root setup step succeeds.

### 4. Prepare Development Mode

On the tablet, have the user:

1. Complete or skip the setup screens.
2. Open **Settings → Security → Development Mode** and turn it **ON**.
3. Set a device password when prompted. You will need this for the root setup.
4. Open **Settings → Storage & Sharing → USB Connections** and choose
   **Connect to Mac**.
5. Connect the USB cable directly to the host.

If the host exposes the PlayBook as a CD-ROM, run:

```bash
eject /dev/sr0
```

The default USB address is `169.254.0.1`. If the user is using Wi-Fi instead,
pass `--device-ip <playbook-ip>` to the remaining commands.

### 5. Run the root setup

```bash
./scripts/root-playbook.sh root --device-password '<password>'
```

If the user does not want the password in shell history or agent logs, ask them
to run this one command themselves. The root setup connects to
`https://169.254.0.1/`; the tablet may show a prompt that must be accepted. Do not
continue if the script cannot reach the device or the root setup fails.

### 6. Install and verify the SSH key

```bash
./scripts/root-playbook.sh ssh-key
```

This creates a 4096-bit RSA key, installs the public key through `qconn:9090`,
and tests key-based SSH. Do not continue to hardening unless the test succeeds.
If it fails, stop and troubleshoot; `qconn:9090` remains open and the root kit is
not yet hardened.

### 7. Harden the root image

```bash
./scripts/root-playbook.sh harden
```

This backs up the original root-kit files, removes the `qconn` door, sets
`PermitRootLogin without-password`, disables password and empty-password SSH,
and fixes permissions. It refuses to run if SSH key login is not working.

Verify the result:

```bash
ssh -F build/playbook-root/ssh/config playbook 'echo ok'
```

That should print `ok`. Confirm port 9090 is closed:

```bash
timeout 3 bash -c '</dev/tcp/169.254.0.1/9090'
```

A non-zero exit is expected. If the script warns that port 9090 is still open,
follow its instructions to find and kill the `qconn port=9090` process from an
SSH session.

## After every reboot

The root is not persistent. Development Mode is off after a reboot, so SSH and
the app installer are unreachable. Have the user:

1. Turn Development Mode back on and reconnect USB as **Connect to Mac**.
2. Re-arm the root:

```bash
./scripts/root-playbook.sh root --device-password '<password>'
```

3. Reinstall the SSH key only if `build/playbook-root/ssh/playbook_rsa` is
   missing or SSH login fails:

```bash
./scripts/root-playbook.sh ssh-key
```

The hardening changes live in `/accounts/devuser` and are restored by the root
setup, so the port-9090 door should stay closed. If the user does not re-run
`root`, the tablet behaves like an unrooted device until they do.

## Installing an unsigned BAR

After rooting, install any unsigned BAR:

```bash
./scripts/root-playbook.sh install \
  --bar /path/to/app.bar \
  --device-password '<password>'
```

`--bar` is required (or set `PLAYBOOK_BAR`). `install` uses the Development Mode
web installer (`appInstaller.cgi`) with the legacy TLS settings the tablet
requires. The tablet may show a password prompt that must be accepted.

## Completion report

Report all of the following:

- Host checks and artifact checksums passed.
- Official image flashed and the tablet booted.
- ROOT V1.4 flashed and the tablet booted.
- Root setup completed.
- `ssh -F build/playbook-root/ssh/config playbook 'echo ok'` returned `ok`.
- Hardening completed and port 9090 is closed.
- The root is tethered: the user must re-enable Development Mode and re-run
  `root` after every reboot.
- Any step that was skipped, any warning that remains, and whether the BAR was
  installed.

Do not claim the tablet is permanently rooted or that the process is complete if
hardening, SSH verification, or port-9090 verification failed.

## Guardrails

- Never flash with a partially charged tablet. Charge from the wall, not from the
  computer's USB port while the tablet is on.
- Never skip `check-device` before a flash.
- Never flash a file whose checksum does not match the values above.
- Never run `-y`/`--yes` without explicit user authorization for that flash.
- Never modify, repack, or replace the official or ROOT images.
- Never leave `qconn:9090` exposed to an untrusted network, and do not port
  forward it.
- Do not print, save, or commit the device password or private SSH key.
- Do not harden before SSH key login works, and do not report success while the
  unauthenticated root door is still open.
