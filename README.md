# CTF toolkit: syslog triage and Windows memory forensics

Built during two incident-response CTF challenges, run from Ubuntu on WSL. All scripts are plain bash. Run them with `bash script.sh` (no `#!` line, so zsh never touches a `!`).

## Setup (once)

1. Download and unzip `ctf_toolkit.zip` anywhere in Windows (for example Downloads).
2. In WSL, copy the scripts to your home folder:

   ```bash
   mkdir -p ~/ctf_toolkit
   cp /mnt/c/Users/tayo/Downloads/ctf_toolkit/*.sh ~/ctf_toolkit/
   ```

   (Adjust the source path to where you unzipped them. Scripts keep their data in `~`, so they work from any folder.)
3. Install the tools:

   ```bash
   sudo apt update && sudo apt install -y p7zip-full python3 python3-venv python3-pip
   ```

## Challenge 1: syslog, compromised Linux workstation

**Task:** the workstation was flagged for suspicious network activity; submit the process ID (PID) involved.

**Method:**

1. Find and copy the log (a syslog file in Windows Downloads appears under `/mnt/c/Users/<name>/Downloads`).
2. Rank every `process[PID]` by how many log lines it wrote. A service like `sshd` forks a new PID per connection, so many one-line `sshd` PIDs are normal.
3. Look for processes that should not be writing to syslog. Here `bash[2703]` wrote 5 lines.
4. Search for download-and-execute indicators. The `bash[2703]` lines contained `curl`, `/tmp/` and `chmod`, which is the classic pattern: download a file, drop it in /tmp, make it executable, run it.
5. Re-read the question wording. "Process that downloaded" and "process that ran the payload" can be different PIDs.

**Run it:**

```bash
bash ~/ctf_toolkit/syslog_triage.sh /mnt/c/Users/tayo/Downloads/syslog
bash ~/ctf_toolkit/syslog_triage.sh /mnt/c/Users/tayo/Downloads/syslog 2703   # also print that PID's lines
```

**Lead PID:** `bash[2703]`. You reported getting the PID; I did not see the final log lines or the accepted answer, so treat this as the lead, not a verified result.

## Challenge 2: Windows memory image, find the hidden item

**Task:** a second workstation on the same network behaved oddly; its RAM was captured. Download the dump (`.7z`), the archive checksum (`.7z.sha1sum`) and the extracted-image checksum (`.raw.sha1sum`), verify them, and submit the full name (path) of the hidden item.

**Method:**

1. `mem_step1_verify.sh`: check the `.7z` hash, extract, check the `.raw` hash. Both must say `MATCH` before you trust the image.
2. `mem_step2_setup_vol.sh`: install Volatility 3 and run `windows.info` to identify the image (Windows confirmed, symbols download on first run).
3. `mem_step3_hidden.sh`: compare `windows.pslist` (the OS's own process list) with `windows.psscan` (scans raw memory). A process in psscan but not pslist, with no exit time, is a hidden candidate. Run `psxview` as a second opinion.
4. Triage by hand. Step 3 produced several candidates, so the filter alone does not name the answer. `client.exe` stood out: PID 4264, parent PID 4688, and a non-standard program name.
5. `mem_step4_find_path.sh client.exe`: confirms whether it is missing from pslist and uses `windows.filescan` to find the file object. Memory showed `\Windows\System32\client.exe`.
6. Add the drive letter if the question wants it: `C:\Windows\System32\client.exe`.

**Run it:**

```bash
bash ~/ctf_toolkit/mem_step1_verify.sh
bash ~/ctf_toolkit/mem_step2_setup_vol.sh
bash ~/ctf_toolkit/mem_step3_hidden.sh
bash ~/ctf_toolkit/mem_step4_find_path.sh client.exe
```

**Answer submitted:** `C:\Windows\System32\client.exe`. One gap: I never saw the `pslist` check for `client.exe` come back (step 4 prints a clear VERDICT line for it), and I do not know whether the site accepted the answer.

## Quick reference

| Goal | Command |
| --- | --- |
| Count lines per process | `grep -oE '[A-Za-z0-9_./@-]+\[[0-9]+\]:' FILE \| sort \| uniq -c \| sort -rn \| head` |
| All lines for one PID | `grep -F -e 'name[PID]' FILE` |
| Download/execute clues | `grep -iE 'curl\|wget\|/tmp/\|chmod\|/dev/tcp\|nc -' FILE` |
| Identify a Windows image | `vol -f IMAGE windows.info` |
| Normal process list | `vol -f IMAGE windows.pslist` |
| Memory-scan process list | `vol -f IMAGE windows.psscan` |
| Cross-check process views | `vol -f IMAGE windows.psxview` (name varies by version; step 2 lists yours) |
| Injected code | `vol -f IMAGE windows.malfind` |
| Network connections | `vol -f IMAGE windows.netscan` |
| File objects (full paths) | `vol -f IMAGE windows.filescan` |

Plugin names change between Volatility 3 versions. `~/memforensics/windows_plugins.txt` (written by step 2) lists the exact names in your install.

## Problems we hit, and the fixes

| Symptom | Cause | Fix |
| --- | --- | --- |
| `zsh: event not found: 0` | zsh reads `!` as history expansion (`[!0-9]`, `#!`) | Use `[^0-9]`, drop the `#!` line, run with `bash file.sh`, or `unsetopt BANG_HIST` |
| Prompt stuck at `heredoc>` | The closing `EOF` line was lost in the paste | Type `EOF` and Enter, or cancel with Ctrl+C and paste again |
| `unexpected EOF while looking for matching "` | Long paste was cut off mid-line | Paste scripts in parts of about 45 lines, or use these files instead |
| `No 7-Zip tool found` | p7zip not installed | `sudo apt install -y p7zip-full` |
| `ensurepip is not available` | python3-venv missing, leaves a broken `~/vol3-env` | `sudo apt install -y python3-venv python3-pip`; step 2 now removes the broken folder itself |
| `A required file is missing` | Downloads not saved where the script searches | Save to Windows Downloads or pass the three paths as arguments |
| Several "strong" hidden candidates, some with normal names like `svchost.exe` | Exited processes can be mistaken for hidden ones if the ExitTime column was not parsed (step 3 now prints a WARNING when that happens) | Check exit times with `grep -i NAME ~/memforensics/psscan.csv`, then triage: odd name or folder, odd parent, creation time out of line |
| Name looks cut off | Windows keeps only 15 characters of the image name | Use `filescan` (step 4) for the full path |

## Reminders

- Treat the memory image as untrusted data: analyze it with tools, never run anything from it.
- Process IDs get reused, so the step 3 comparison matches on PID alone. Verify a candidate by name and times before submitting.
- Always read the question's wording: PID vs name vs path, with or without a drive letter.
