# WinARM image factory — v0.1.13 (integration draft)

Build host: Apple Silicon macOS. Guest: Windows 11 IoT Enterprise LTSC 2024 ARM64. This is an experimental implementation for a disposable test-VM environment, **not a tested or fully stripped release**. No Windows binaries or proprietary inputs are bundled. Read each gate before proceeding. Never attach a physical disk to this builder. No `clean` is scripted. This repository assumes QEMU/HVF with NVMe storage; adapt only after we have evidence from your machine.

## v0.1.13: runtime finalization repeatability

Fix the Step helper's case-insensitive variable shadowing by passing service
names explicitly into its script block. Query WinRE first, skip disable when
already disabled, and verify the disabled state before deleting any payload.
An unrecognized status or unexpected exit remains a failure. No new pruning
operations or offline changes. Host-side tests include static regression
checks; the PowerShell changes need testing on Windows.

## v0.1.12: runtime finalization

The existing finish.ps1 now includes the five verified service changes, safe
removal of an inactive stale pagefile, browser-only Edge uninstall using its
registered arguments (exit 0 or 19 followed by verification), and commit-limit
reporting. It checks WebView2 registration and executable before and after
removing Edge. These checks are not a functional WebView2 test. Use -KeepEdge
to opt out of browser uninstall, and -MeasureOnly for a non-configuring report.
Run after OOBE, then reboot and run again if a pagefile was active. No offline
registry writes or first-kernel-boot paging guarantees are introduced here.
Existing instances do not automatically receive the updated script. It is
staged on new clones by prepare-instance; no WIM or master changes are made.

## v0.1.7: pruning preflight diagnostics

Promotion writes a CRLF master marker; existing exact master markers are normalized before a prune-prep job. The guest reads the marker using CMD `set /p` and logs each preflight guard failure. No failed guard is bypassed. Retry a failed preflight with `python3 builder.py run prune-prep --approve` after clean shutdown; do not reset an in-progress marker. No new WIM extraction is required.

## Integration checkpoint: staged pruning (v0.1.6)

For an existing successful service run with a promoted master, execute
`python3 builder.py run prune-prep --approve` and launch `c:\\r` in WinPE.
The stage requires the existing offline tree with marker `master` and `master.json`.
It will never reapply a WIM. It collects before/after MUM and WinSxS manifest names,
removes eight explicitly selected capabilities, seven printing/search features and
the six existing documented IoT removable features. It stops before ResetBase,
raw filesystem pruning, service edits, WIM capture or deployment. Keep the
canonical WIM and its independently verified backup. A failure after the first
mutation leaves marker `prune-prep-in-progress`; do not run service or legacy
prune to recover. Send diagnostics for a targeted resume. A successful pass
sets marker `prune-prep-complete`; this is not a finished pruned image.
The old `prune` stage is blocked while either marker exists.

## 0. Install tools and run preflight

```sh
brew install python qemu wimlib mtools
brew tap nohajc/anylinuxfs
brew trust nohajc/anylinuxfs
brew install anylinuxfs
cp config/local.example.json config/local.json
# edit config/local.json: ISO path, downloaded MSUs directory, correct WIM indexes
python3 builder.py preflight
python3 builder.py report
```

**First iteration: stop here and send `runtime/diagnostics.zip`.** The preflight reads ISO metadata; it does not create a disk or service Windows. Check `install_index` is IoT Enterprise LTSC ARM64, not Enterprise LTSC or another edition. Confirm `boot_index` is the actual bootable Setup image (usually 2). `preflight` is diagnostic and logs individual failures rather than proving readiness. QEMU firmware override is configurable. If you have an alternative VM backend, keep the stage scripts and replace the host launcher later.

Required before `prepare`/`service`: extract native ARM64 Windows wimlib 1.14.5 or newer from https://wimlib.net/ (experimental ARM64 build; keep DLLs alongside EXE); set `wimlib_arm64_dir`. Use the three matching UUP OpenSSH CABs (`OpenSSH-Server-Package.cab`, `OpenSSH-Server-Package-arm64.cab`, `OpenSSH-Server-Package-arm64_e5f44f05.cab`) in `openssh_dir` (empty means `updates_dir`). No FoD ISO needed for this test. The builder stages the large CAB under `OpenSSH-Server-Package~31bf3856ad364e35~arm64~~.cab` and uses `/Add-Capability /LimitAccess` before applying updates. The old package setting is ignored. The smaller CABs are retained as metadata only. Set `ssh_public_key` to an existing **public** key path if desired. Optional signed ARM64 NetKVM driver directory (and only required VM-specific drivers) goes in `drivers_dir`. Original Setup PE may not have all DISM operations or drivers; we will test and can switch to current ARM64 ADK PE if needed.

## Runtime disk space and v0.1.1 upgrade

Preflight confirmed index 2 = IoTEnterpriseS and boot index 2. For an existing v0.1.0 configuration set `install_index` to 2 and keep `boot_index` at 2. Preserve your actual paths; `fod_dir` is no longer used. The example uses 60 GiB minimum free host space at prepare, a rough initial safety threshold, not a guarantee. The preflight's 25 GiB free is not sufficient for the whole build. Prefer 80–100 GiB or more free, especially with old trees and reference images. `set -gx WINARM_RUNTIME /Volumes/ROOMY/winarm-runtime` (fish) before **every** invocation, or keep the default `runtime/`. Use a local APFS volume for sparse files and cloning. Never change locations while a VM/mount is active; the state and lock live alongside the disks. The v0.1.1 runner explicitly waits for the anylinuxfs VM to exit at unmount. Confirm unmount succeeds before attaching to WinPE.

## v0.1.5 integration fix

After the verified v0.1.4 OpenSSH failure and successful manual canonical CAB installation, run `python3 builder.py run service --resume-from-ssh`. It checks the most recent service job is the known pre-LCU failure and verifies the existing image edition, original build, installed SSH capability and pending state. It never reapplies the original WIM on this path. It is not a generic retry after failed update installation. Check `checkpoint.txt`, console and DISM logs before deciding how to proceed after any failure. Keep custom PE disabled.

## v0.1.4 integration fix

`run service` now prints and logs the configured KBs, actual staged names and sizes, and exact matches before queuing a job. `check-inputs` runs the same inventory without booting a VM or servicing Windows. Verified AppleDouble MSU metadata files are removed only from WORK package directories; other unexpected MSU entries fail closed. Source downloads are not modified. No need to rerun prepare unless a required input is missing or incorrect. Original ISO remains the working boot path; the custom FAT disk has not booted successfully. Keep `use_custom_pe=false` for now.

## v0.1.3 integration fix

The v0.1.2 probe reached ARM64 architecture detection, but `CALL :exec dism /English /?` displayed CALL help rather than executing DISM. Replace the help invocation with read-only `DISM /Get-WimInfo` on index 1 of the exported single-edition WIM. This also tests WIM access through DISM. The new static test prevents forwarding `/?` via CALL in guest batch scripts; it is not a Windows execution test. No need to rerun prepare or recreate WORK. Queue a new probe, use `c:\r` (substitute the actual WORK drive letter), then collect diagnostics.

## v0.1.2 integration fix

Do not recreate WORK. After updating source, `python3 builder.py run probe` stages a fresh guest job and extracts a native `findstr.exe` from the already-exported original WIM using macOS wimlib. It verifies the PE machine and logs SHA-256; guest startup then tests the executable before doing anything else. This is an untested workaround for the original Setup PE missing findstr. If prepare was incomplete, rerun `prepare` (existing verified files are reused). The mount point is created automatically before every mount. Mount/unmount operations now log to `logs/mount.log`. A successful `C:\r` automatically shuts down; a failed job stays visible. Use a fresh job rather than retrying an old request.

## 1. Initialize WORK once

```sh
python3 builder.py init-work
```

This creates a 256G **logical sparse** raw disk at `runtime/work.raw`, starts an ARM64 QEMU guest with only the blank WORK disk and read-only original ISO. It does not auto-partition. In Windows Setup use Shift+F10 (on some Mac keyboards Fn+Shift+F10). If firmware prompts to boot CD, select it. Do not click Install. In the console:

```cmd
diskpart
list disk
```

Verify the only writable disk is the newly created 256 GiB NVMe (serial WINARMWORK; use `detail disk`). Select that verified disk number, NOT a guessed value. The following is interactive DiskPart input; replace N with verified number:

```text
select disk N
detail disk
convert gpt
create partition primary
format quick fs=ntfs label=WORK
assign letter=D
exit
```

If D: is occupied choose a free letter and adjust the next command. Do not use `clean` or format an existing volume. Write the marker, shut down cleanly:

```cmd
echo WINARM-WORK-V1>D:\WINARM-WORK.ID
wpeutil shutdown
```

If the guest didn't boot, `init-work` will not overwrite the existing disk: use `python3 builder.py boot-pe` after diagnosing. Initial boot is deliberately interactive. The original ISO is never modified.

## 2. Stage files, test the builder

```sh
python3 builder.py prepare
python3 builder.py run probe
python3 builder.py report
```

`prepare` uses `anylinuxfs` (`ntfs3` by default, configurable), verifies the identity marker and copies input files with SHA-256 readback checks (MSUs with 40-hex filename suffix also SHA-1 checked). It exports the selected original WIM index to WORK using source-matching LZX compression (avoids unnecessary expansion). If your original ISO contains ESD instead, stop and send output. Stale package cohorts are refused; archive them on WORK between monthly builds. No macOS edits to extracted Windows trees: NFS is used only for ordinary files and WIM archives. The host lock and mount lease cover this runner; they cannot protect against manually launched unrelated QEMU/anylinuxfs processes. Do not mount a disk concurrently with any VM.

When original Setup PE starts, Shift+F10. Use short commands to find the WORK volume, then run the root launcher:

```cmd
diskpart
list vol
exit
c:\r
```

Replace C with the actual WORK letter. The root launcher shuts down automatically on success; after FAILED run `wpeutil shutdown`. Do not force power off except when necessary. Host automatically collects the job logs after QEMU exits. A queued job is one-shot; after a failure use a new `run` command, never reexecute the old request. The runner preserves old offline trees by renaming, never auto-erases them. They can occupy a lot of physical storage; after reviewing logs, delete obsolete trees **in WinPE** (e.g. `rd /s /q D:\offline-old-<verified-id>`), not via NFS. No power-off while DISM is still executing.

Optional after original PE probe succeeds:

```sh
python3 builder.py make-pe
# set use_custom_pe=true in config/local.json, then run probe again
```

This creates a small FAT32 boot-only raw USB image with patched boot.wim and the original EFI/BCD/boot.sdi files. It doesn't rebuild an install ISO. UEFI superfloppy boot, WIM boot index, case-sensitive paths and mtools limits are not yet verified. Switch `use_custom_pe` back to false to fall back to original ISO. Patched WinPE automatically finds WORK and starts the queued script, but pauses for disk gates and shutdown. It deliberately does not blindly power off on errors.

## 3. Service the master candidate

```sh
python3 builder.py run service
python3 builder.py plan
python3 builder.py report
```

Initial source = `inputs/original.wim`. Applies to `WORK:\offline`, installs SSH from the staged UUP CAB if not already installed, verifies capability state before and after the LCU, applies initial prerequisite KB5060842 using its own checkpoint folder and then KB5132061 using its own checkpoint folder, finally installs configured .NET MSU. The two cohorts both contain KB5043080; disk use is not the target optimization here. Microsoft explicitly documents KB5060842 as a minimum prerequisite and KB5043080 as the checkpoint for KB5132061. Keep unrelated MSUs out of the cohort. The scripts use `/Add-Package` targeting the newest file in each cohort rather than relying on unspecified directory ordering. `KB5132061` targets OS build 26100.9974 (Nov 10, 2026); the update's servicing stack requirement needs checking in the actual package inventory. Package installation may be pending. Older PE may reject the newer SSU or fail to resolve checkpoint updates; return DISM/CBS logs rather than bypassing errors.

Capture XPRESS using DISM into a partial WIM; verify using native wimlib; rename only after successful capture/verification. This is `artifacts/vanilla-candidate.wim`, **not yet the verified master**. Inspect `after-Packages.txt`, `after-Capabilities.txt`, registry version, `pending.txt`, `reboot-required.txt`, `after-reboot-registry.txt`, and DISM/CBS logs. `plan` only highlights candidate package names, never auto-selects packages for removal. It is critical that we see the actual package inventory before targeting Defender, Edge or WU CBS payloads. Check the captured WIM metadata too.

## 4. Online verification and finalization gate

Offline package inventory cannot prove all applicable updates are installed. Preserve a vanilla candidate and boot a disposable reference raw disk:

```sh
python3 builder.py run reference
```

The runner pauses in a nested cmd shell. Use DiskPart to identify the **blank** 32 GiB target NVMe (WINARMTARGET), not the 256 GiB WORK or read-only PE media. Inspect `list disk`, `select disk N`, `detail disk`, `list partition` before using these commands:

```text
convert gpt
create partition efi size=200
format quick fs=fat32 label=WINARM_EFI
assign letter=S
create partition msr size=16
create partition primary
format quick fs=ntfs label=WINARM_TARGET
assign letter=W
exit
```

Exit nested cmd with `exit`, type APPLY when the worker prompts. It checks labels, marker, blank Windows/EFI paths; it does **not** cryptographically identify a disk, so the manual gate is essential. The reference uses normal DISM apply (not LZX) so online servicing remains practical. It gets the validation script and optional drivers. Shut down PE when prompted. Boot reference (WORK is NOT attached):

```sh
python3 builder.py boot-target --reference --network
```

Network uses virtio-net-pci and QEMU user networking with host port bound to 127.0.0.1; signed ARM64 NetKVM may be required. If Windows doesn't start, return boot details. Enter audit mode at OOBE via Ctrl+Shift+F3 when available, or use normal OOBE and a temporary local administrator. Audit is preferable if recapture will be necessary. Run elevated PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\winarm-validate.ps1 -ScanUpdates
```

Inspect `C:\ProgramData\WinArm\validation\report.json`. Install applicable desired updates on the intact reference, reboot and repeat scan until successful and no applicable updates remain (including any optional updates you actually require). WUA default service scan does not cover all product channels: check Defender engine/platform/signatures, Edge and WebView2, other application updates, firmware/driver updates and WinRE separately. If maintaining an updated WinRE, get current Safe OS DU and service the nested winre.wim with Microsoft guidance before promotion. Dynamic Setup updates are unnecessary since we bypass Setup; no claim that the canonical master is a bit-identical MS image. Initial v0.1 does not automate downloading/applying the independent updates. **Don't promote until evidence is reviewed.**

If offline candidate had no pending operations and online reference did not require extra changes, the candidate itself can be promoted after review (including independent product versions, which may change automatically while connected). If reference did require changes, recapture is necessary. In the reference VM, after review and final validation, run:

```cmd
%WINDIR%\System32\Sysprep\Sysprep.exe /generalize /oobe /shutdown
```

Only after successful shutdown and no sysprep error. `reference-report` collects online reports back to WORK by booting PE with reference attached; assign W: to the correct reference volume, then exit nested shell. If recapture is needed, archive the previous `vanilla-candidate.wim` via host mount, unmount, then run recapture (which collects report, removes builder validation artifacts, checks package pending status, and captures). Drivers or other changes made on reference may be included in that generalized master; keep a pure Microsoft ISO/original WIM separately. A reference that has been provisioned with personal accounts should not be recaptured. Sysprep behavior and generalized-image validity must be tested.

```sh
python3 builder.py run reference-report
# if recapture needed, archive previous candidate first using mount/unmount
python3 builder.py run recapture --approve
python3 builder.py report
# after reviewing all evidence and checking actual WIM bootability:
python3 builder.py promote --approve --evidence 'reviewed online scan and component versions; pending cleared; report job ...'
python3 builder.py backup ~/winarm-master-backup/26100.9974
```

`promote` verifies WIM integrity, preserves previous master under a unique filename and records SHA-256 + manual evidence. It does NOT make an automated all-updates guarantee. `backup` will refuse to overwrite a different master. Don't rely solely on WORK for durable backups. Master is serviceable, includes OpenSSH FoD (not strictly vanilla Microsoft), and never receives destructive pruning. OpenSSH startup/key configuration belongs only to derivative.

## 5. Prune (first baseline only)

Review the actual ARM64 `plan` output and send us the service logs before this. This first iteration uses conservative exact-name removal for language/printing/IoT features, deletes the recovery WIM and disables selected offline services including WU/Defender/Edge where present. The IoT removals use Microsoft's `@Package` method. **Physical Defender/Edge/WU removal and exact Store/AppX removal are not implemented until we inspect the actual image's packages**. Configuration lists allow exact reviewed identities. Unsupported package removal can fail; don't bypass failures or use broad WinSxS wildcards. Preserve all former experimental categories, including CBS, TrustedInstaller, WebView2, AppX infrastructure, media, shell, accessibility, RDP, fonts and drivers. This baseline is not the final requested unserviceable runtime. If IoT removal or ResetBase fails due to pending operations, we will need to adjust staging/finalization; do not ignore the failure.

```sh
# Only after approved candidate and inventory review:
python3 builder.py run prune --approve
python3 builder.py report
```

If the original offline tree exactly corresponds to the promoted candidate and has not been modified, the runner reuses it (marker consumed before modifying). Otherwise it applies master fresh. Do not manually modify WORK offline trees. Any prior pruned.wim must be archived before retry. It captures `artifacts/pruned.wim`; baseline validation still required. Config files are kept on the host and copied to WORK per job. Keep manual removal decisions in version control. If a component is not found, list absence in logs; actual CBS removal must be proven by post-inventory and payload inspection, not just service state.

## 6. Deploy actual target

```sh
python3 builder.py run deploy --approve
```

Partition manually just like reference, with the same labels, using the newly created `target.raw` (not reference/WORK), then exit nested cmd and confirm APPLY. The guest applies pruned WIM via native ARM64 wimlib `--compact=lzx --check`, injects optional drivers, adds validation/provisioning scripts and public key if supplied, runs BCDBoot, verifies ARM64 UEFI fallback and logs BCD. All scratch stays on WORK; the target is not used before deployment. Driver injection after LZX adds a small number of uncompressed files; a later iteration can integrate drivers into the pruned WIM before capture to eliminate this. No recovery partition, 200 MB ESP, 16 MB MSR. Target logical capacity defaults to 32G, not physical allocation. Do not attach final raw to macOS NTFS. After clean PE shutdown, `runtime/target.raw` is the pre-OOBE deployment artifact. Target is on host APFS (not inside WORK) so it can be attached independently without concurrent access to the NTFS workspace.

```sh
python3 builder.py boot-target --network --name test-001
```

The runner creates an APFS clone at `runtime/instances/test-001.raw` and boots it, preserving `target.raw` unchanged. Run the same named command to reboot that instance. Use `--port` for a different local SSH port. The runner serializes its own operations; concurrent instance orchestration is a later extension.

Finish OOBE with local admin account. Run elevated PowerShell (if public key was configured):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\winarm-configure-ssh.ps1 -PublicKeyFile C:\Windows\Setup\Scripts\winarm-ssh.pub
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\winarm-validate.ps1
```

Or provide a public-key file by other means. Do not run `-ScanUpdates` on pruned VM. SSH script enables service, key-only auth, proper administrator authorized_keys ACL and firewall; host keys generated in guest. Test from macOS while VM runs (second terminal):

```sh
ssh -p 2222 LOCAL_ADMIN@127.0.0.1
```

Check ARM64/x86/x64/ARM64EC fixtures by passing `-FixturesDir C:\fixtures` to validator (supply your own known-good test binaries `arm64.exe`, `x86.exe`, `x64.exe`, `arm64ec.exe`; no bundled binaries). Check actual toolchain, MSI, .NET, TLS, filesystem semantics, COM/WMI and disk/memory/boot timings. `validate.ps1` observations are not a full test suite; inspect results. If you need to share target validation, copy report via SSH to host (after authentication) or paste results. No automatic OOBE/sysprep of pruned guest yet; deliberate until first successful boot. Do not bake a private host key or password into clones. For v0.1 clone pre-first-boot disk after PE shutdown, before OOBE. For a later fully provisioned template, generalize on a supported image before destructive pruning, design a per-clone identity initialization, and remove/regenerate SSH host keys. Do not simply reuse an already personalized disk for simultaneous clones.

```sh
# A preboot golden disk, not an active VM disk:
cp -c runtime/target.raw /path/to/instance-001.raw
ls -lh runtime/target.raw
du -h runtime/target.raw
```

## 7. Monthly refresh

Update KB config and source MSUs, archive stale MSUs on WORK, `prepare`, then:

```sh
python3 builder.py run service --base vanilla-updated.wim
```

Only target LCU/checkpoints as needed (initial June prerequisite is applied only to original). Review release notes for changed prerequisites. Verify reference again, promote, backup, prune from new master, deploy. Archive old candidate/pruned/target artifacts before starting new corresponding stages; do not remove previous validated disk until replacement passes tests. No automatic fetcher or current-update catalog scraping in v0.1; release-specific cohorts remain explicit and reviewable. `python3 builder.py mount`/`unmount` for moving ordinary artifact files only. `status`, `collect`, `report` for debugging.

## Logs and recovery

- `runtime/state.json`: host job IDs, statuses, QEMU lease; `runtime/logs/*.qemu.log`.
- `WORK:\jobs\<id>`: request, status, console log, DISM log, latest command stdout, package/feature/capability/AppX/driver inventory, CBS and registry version/pending evidence, online reports if collected.
- `python3 builder.py report`: zip containing host-collected logs, not WIMs or raw files. Review local paths, device info, logs for secrets before sending. Never send private keys, password, product key or an actual user hive.
- A stale host lock directory (`runtime/lock`) or VM lease is intentionally fail-closed. Check QEMU and anylinuxfs are genuinely stopped; never remove lock during active build. If stale after interruption, remove empty lock directory manually then `python3 builder.py recover --confirm`. NTFS may need a Windows `chkdsk` check before retry. Don't force mount a dirty filesystem.
- Candidate/pruned captures use `.partial.wim` and only rename on success. Archive incomplete captures manually, preferably from WinPE. A failed job never promotes a master. New jobs don't resume mid-DISM transaction: fresh source or reference finalization is safer.
- `anylinuxfs` can refuse a dirty NTFS volume. Inspect `anylinuxfs status`, `anylinuxfs log`, `mount`, and QEMU process list. Never use a force mount to work around dirty state.

## References / decisions

- Microsoft KB5132061: https://support.microsoft.com/en-us/servicing/os/windows-11/2026/11/kb5132061-windows-11-24h2-25h2-26h2-security-update
- Checkpoint cumulative updates: https://learn.microsoft.com/windows/deployment/update/catalog-checkpoint-cumulative-updates
- DISM operating system package options: https://learn.microsoft.com/windows-hardware/manufacture/desktop/dism-operating-system-package-servicing-command-line-options
- FoD: https://learn.microsoft.com/windows-hardware/manufacture/desktop/features-on-demand-v2--capabilities
- IoT supported removals: https://learn.microsoft.com/windows/iot/iot-enterprise/optimize/removable-packages
- wimlib: https://wimlib.net/man1/wimapply.html ; https://wimlib.net/
- anylinuxfs: https://github.com/nohajc/anylinuxfs

Host Python syntax and pure helper tests were run in Linux; no Mac/WinPE/Windows runtime was available. No WIM or Windows image has been built or verified. Important uncertainties: original PE DISM compatibility, QEMU boot/firmware + drivers, native ARM64 wimlib and LZX, exact CBS identities/IoT features, pending cleanup, independent update completeness, generalized capture and first boot. These are the purpose of staged diagnostics, not assumptions of success.

### v0.1.8: second supported pruning pass
After successful `prune-prep`, run `python3 builder.py run prune-extra --approve`.
This stage uses the existing tree, removes the Sense capability and disables the
default Defender definitions feature with `/Remove`, injects signed NetKVM from
`netkvm_dir` (default: `updates_dir/netkvm`), and inventories the result. No
capture, cleanup, or deployment occurs. It does not claim that Defender Antivirus
or Windows Update has been fully removed. If the stage fails, preserve the
in-progress marker and collect logs. Do not run legacy prune.
Run `python3 builder.py component-report` after shutdown to collect package MUM
files and selected component manifests into a separate ZIP in the runtime.
This host operation reads ordinary metadata files only. It does not delete or
modify the offline Windows tree. Review archive before sharing.


### v0.1.9: bounded fixed-point capability/feature pass
`python3 builder.py run prune-extra --approve` can resume the specific v0.1.8
failure documented by a failed first Sense removal with explicit CBS permanence.
It rechecks the existing offline image and never reapplies the WIM. The
permanent Sense package is retained on that resume, not modified. Fresh runs
record permanent rejections and skip them in later passes. The approved
`extra-capabilities.txt` and `extra-features.txt` lists are queried each pass;
a pass repeats only if a verified state transition occurred. A disabled feature
without explicit payload-removed state is reported as unverified. Only the
observed CBS cannot-uninstall code is deferred; unexpected errors, pending
operations, reboot requests or detected corruption stop the job. Maximum 32
passes; the final pass report distinguishes remaining blockers from removed
items. IoT-specific package and AppX removal loops are not part of this revision.
The stage then injects signed NetKVM as before, and performs inventory checks.
No capture, cleanup or target deployment. Review `removal-pass-*.txt`,
`removal-attempts.txt`, `removal-permanent.txt` and per-attempt DISM logs.
A successful stage means the supported pass finished, not that every component
was removed. Guest batch code still requires testing in ARM64 WinPE.

### v0.1.10: component store cleanup
After collecting a successful prune-extra job, run `python3 builder.py run cleanup --approve`.
This uses the existing derivative only, measures the component store with
AnalyzeComponentStore, runs StartComponentCleanup /ResetBase, then inventories
the result, scans health and measures the store again. ResetBase prevents
uninstalling the superseded update baseline; the canonical WIM remains untouched.
The stage refuses unknown or interrupted source markers. If cleanup fails,
collect reports, do not reset the marker or reapply the master automatically.
No WIM capture or target writes. Review before-store.txt, after-store.txt,
cleanup-result.txt, after-scanhealth.txt and checkpoint.txt. Guest behavior has
not been tested on Windows. Physical removal of remaining protected components
is not implemented here.

### v0.1.11: provision an existing LZX baseline without redeployment

This experimental stage uses the already verified, never-booted `runtime/target.raw`
(or `$WINARM_RUNTIME/target.raw`), NOT an audit-mode instance. It clones the disk
on APFS, attaches partition 3 via anylinuxfs, and writes only ordinary new setup
files and an ARM64 answer file. The original target, WIMs, work disk, and cleanup
state are untouched. A unique randomly generated temporary local password is
stored in the clone and a mode-0600 host `.login.txt` file; do not share either.
No private SSH key is copied, no automatic logon, and SSH permits public-key
authentication for `dev` only. Host keys are generated during specialize.
The clone is not a generalized golden image; do not clone it after first boot.

```
python3 builder.py prepare-instance --name runtime01 --key ~/.ssh/id_ed25519.pub
python3 builder.py boot-target --network --name runtime01
```

Use a second host terminal, and use a separate host-key file for each instance:

```
ssh -o UserKnownHostsFile="$WINARM_RUNTIME/instances/runtime01.known_hosts" -p 2222 dev@127.0.0.1
```

Check the first-use fingerprint (logged in the guest `specialize.log`). Wait
until Windows finishes OOBE (do not enter Audit Mode). The temporary console
password is available in `$WINARM_RUNTIME/instances/runtime01.login.txt` if
needed. The answer file may contain this password until Setup removes it; never
share the raw clone or Setup logs without reviewing them. No password is in the
WIM or regular builder diagnostic reports. Run from the SSH PowerShell session:

```
powershell -NoProfile -ep bypass -f C:\Windows\Setup\Scripts\WinArmRuntime\finish.ps1
Restart-Computer -Force
```

If the QEMU process exits, boot the *same* named instance again. Reconnect and
run `finish.ps1 -MeasureOnly` to verify that `activePagefiles` is empty,
`automaticManagedPagefile`, `pagefile`, and `hiberfile` are false, and the two
WinRE paths are absent. `finish.ps1` disables automatic pagefile management,
removes pagefile settings, disables hibernation and disables WinRE via reagentc
before attempting to delete its two known WIM paths. The pagefile may remain
active until restart. It reports exact errors and disk/RAM metrics. The first
specialize pass attempts the registry configuration early, but actual no-pagefile
behavior is not assumed until verified after reboot. No cleanup of CBS InFlight
or security/update/browser payloads is performed by this release. WebView2 and
shared libraries remain untouched. Use `--ram-mb` on `boot-target` for a smaller
budget after the first boot is verified; initially keep 6144 MiB.

Shut down Windows normally, then `python3 builder.py instance-report --name
runtime01`. This ZIP is allowlisted to provisioning logs and runtime JSON only.
Do not include `.login.txt`, Panther logs, SSH private keys or instance images.
If the first boot fails, preserve the clone and logs; the preboot baseline is
unchanged. Use a fresh unique name for retries; incomplete clone preparations
are refused by `boot-target`. No Windows guest execution of these changes was
performed by the author. XML parsing and host-side unit tests are not a substitute
for Windows Setup schema or runtime validation.


### v0.1.14: executable compatibility smoke test

The `guest/compat` directory contains a freestanding Win32 test compiled for
ARM64, x86 and x64, with source and a rebuild script. It checks Windows loader
and basic kernel32 calls on an ARM64 host; it does not prove general application
compatibility or ARM64EC/WebView2 functionality. No network or runtime packages
required. New prepared instances include the probes in
`C:\\Windows\\Setup\\Scripts\\WinArmRuntime\\compat`.
For an existing instance, SCP the directory and run
`powershell -NoProfile -ep bypass -f .\\compat\\test.ps1`.
The report is included in `instance-report`. Exit 0 from the PowerShell runner
means all three probes returned 42 and printed their success message.

### v0.1.15: compatibility test harness correction

Capture exit codes using an explicitly owned .NET Process and capture plain stdout/stderr strings asynchronously. The probe binaries are unchanged. Windows integration retest required.

### v0.1.16: offline continuation and separate next deployment

For the previously tested ResetBase derivative only (including the historical
`cleanup-in-progress` marker after the offline MumX report), use
`python3 builder.py run finalize-offline --approve`. This uses the existing
WORK offline tree, records before/after inventories, removes the four verified
late capabilities, checks their resulting states, checks for pending servicing,
and configures no paging, no hibernation/fast startup, no crash dumps, and the
five verified service start types in every offline SYSTEM control set. It
captures and verifies `artifacts/pruned-next.wim`; it never overwrites the master
or `pruned.wim`. It does not perform another ResetBase or claim the previous
offline health discrepancy is resolved. The original offline tree is modified;
interruption requires review, not marker reset. Online health validation of a
fresh clone is mandatory. The three rejected IoT feature names are not added.

After successful collection use `python3 builder.py run deploy-next --approve`.
Follow the existing manual S:/W: partition and APPLY prompts for the new blank
`target-next.raw`. The original target and instances are unchanged. Use
`python3 builder.py prepare-instance --source next --name runtime02` followed by
`python3 builder.py boot-target --network --name runtime02`. Do not enter audit
mode or alter protected executables. Run the embedded `finish.ps1` after OOBE,
reboot, run it with `-MeasureOnly`, then run the embedded `compat/test.ps1`,
`dism /online /cleanup-image /scanhealth` and `sfc /verifyonly`. Confirm no active
or on-disk pagefile, hiberfile or swapfile. The offline registry behavior and
fresh-instance finalization require integration testing. Existing provisioning
still uses network access during OOBE; WebView2 version is not yet pinned.
No additional protected component payloads are removed by this release.

### v0.1.17: isolated runtime acceptance and cleanup

Preserve the validated runtime02 disk with a clean-shutdown APFS clone before
mutating it. `boot-target --network --isolated --name runtime02 --ram-mb 6144`
adds QEMU SLIRP `restrict=on` while retaining the explicit loopback SSH forward.
It is opt-in and does not guarantee isolation against hypervisor vulnerabilities.
Existing network behavior is unchanged unless requested. Check SSH still works.
Do not use this option to provision a new image expecting online WebView2 updates.

Copy `guest/accept.ps1` to the current instance using SCP. From elevated SSH,
run `powershell -NoProfile -ep bypass -f .\accept.ps1 -Cleanup`. The script
checks setup and pending servicing, optionally runs supported online component
cleanup without ResetBase, then checks DISM, SFC, the four removed capabilities,
no paging/hibernation, the five service states, WinRE, browser registration and
WebView2 files, and the existing compatibility probes. It records before,
after-cleanup and after-validation NTFS usage. A clean reboot and a repeat run
without `-Cleanup` are required for acceptance. Reports are in
`C:\ProgramData\WinArm\runtime\accept.json` and `accept.log`, included by
`instance-report`. English output matching is intentional for the en-US image;
unexpected output fails closed. The script does not repair files, change security
services, delete WinSxS files, or perform ARM64EC/WebView2 functional tests.
No Windows or QEMU integration test was performed by the author.

A provisioned clone is a rollback checkpoint, not a generalized golden image:
it contains the same machine/account credentials and SSH host keys as its source.
Do not boot it as an independent instance or distribute it. No generalization
or automatic credential rotation is introduced by this release.

### v0.1.18: prefinalized derivative WIM, maximum compression

Normal tests continue using `boot-target --network`; `--isolated` is optional only.
Preserve `vanilla-updated.wim`, its master metadata and independent backup. The
current migration uses the validated, never-booted `target-next.raw` as a CoW
scratch reference. No credentials from runtime01 or runtime02 enter the WIM.

1. Shut down the running VM and run `python3 builder.py space`. Retire obsolete
   artifacts only after confirming that `pruned-next.wim`, `target-next.raw`
   and runtime02 are intact. Keep canonical inputs and backup. The old
   `pruned.wim` and `target.raw` are not used by this factory route; retiring
   them disables the legacy baseline deployment. Named existing instances no
   longer require target.raw. APFS shared block sizes are not additive.
2. Download the current ARM64 Evergreen **Standalone Installer** (not the
   bootstrapper or Fixed Version archive) from Microsoft's WebView2 download
   page. Keep the exact installer as a build input. Use
   `python3 builder.py prepare-factory --webview2 /path/to/installer.exe`, then
   `python3 builder.py boot-factory`. This factory VM alone has no NIC.
3. At initial OOBE press Ctrl+Shift+F3, enter audit mode, close Sysprep's GUI
   without selecting any action. From an elevated command prompt run
   `C:\factory\factory.cmd`. The script checks the input SHA256 and Microsoft
   Authenticode signature, installs the standalone WebView2 runtime, checks its
   registered version and native PE architecture, runs the tested finalizer,
   runs ResetBase and health checks, and invokes Sysprep /generalize /oobe /shutdown.
   If it stops, inspect the logs; do not boot a successfully sealed reference
   again. An offline trust-validation failure is not a reason to bypass signing.
4. `python3 builder.py run factory-capture --approve`, then `c:\r` in WinPE.
   At the nested shell assign W: to the existing factory Windows partition (not
   WORK) with DiskPart and exit. Capture requires Sysprep's generalize/reseal
   state, no pending packages or dev profile, and copies factory logs to WORK.
   `pruned-final.wim` is captured with DISM /Compress:max (LZX), verified with
   wimlib, and only then renamed. Temporary installer/scripts, factory logs,
   paging files, and ordinary scratch files are excluded from capture.
5. `python3 builder.py run deploy-final --approve`; partition the new target
   in the normal way. `prepare-instance --source final --name runtime03`, then
   `boot-target --network --name runtime03`. Run `accept.ps1` without cleanup
   from the installed WinArmRuntime directory. No heavy finish script needed.
   Check WebView2 version, WinRE absence, pagefile absence and integrity after
   Sysprep/OOBE. If acceptance fails preserve the baseline, not the final label.

Limits: no supported physical Defender/Windows Update component removal was
established for this LTSC build; these payloads and CBS dependencies remain.
Existing Windows Update service configuration plus automatic update policy are
not physical removal. WebView2 update infrastructure remains and the runtime
may update later on connected guests. Installer version is recorded, not a
promise of future version pinning. ARM64EC/WebView2 functional tests are still
outstanding. Sysprep and maximum-compression capture of a compact source are
new integration paths; fail closed if Windows does not accept them. Do not
apply ResetBase to the canonical master; use it on the disposable derivative.
