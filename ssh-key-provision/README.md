# SSH Key Provision

A Bash utility for provisioning SSH public keys to one or many remote hosts using `ssh-copy-id`. Supports single-host and bulk operations, key generation, parallel execution, dry-run modes, and automatic resolution of host key conflicts.

## Background

Setting up SSH key-based authentication across a large number of servers is repetitive and error-prone when done manually. This script automates the process — it copies a public key to every host in a list, detects whether the key is already present, handles host key conflicts automatically, and logs every action for auditing. It can also generate a new key pair and use it immediately in the same run.

---

## How It Works

1. Reads one or more target hosts from a `-hn` flag, a host list file (`-l`), or both
2. Optionally generates a new key pair with the specified type and passphrase
3. Auto-detects the best available public key in `~/.ssh` if none is specified
4. For each host:
   - In `-dry-test` mode: prints the plan, no network call
   - In `-test` mode: checks SSH connectivity, prints the plan, no key copy
   - In normal mode: runs `ssh-copy-id` and classifies the result
5. Detects host key conflicts and resolves them automatically via `ssh-keygen -R`
6. Logs all results to a file next to the script
7. Prints a summary of copied / already-existed / fixed / failed counts at the end

---

## Requirements

- Bash
- `ssh-copy-id` (standard with OpenSSH)
- `ssh-keygen` (standard with OpenSSH)
- `flock` (standard on Linux, part of `util-linux` — required for parallel mode)

---

## Parameters

### Target (at least one required)

| Flag | Description |
|------|-------------|
| `-hn <hostname>` | Single target host |
| `-l <file>` | File containing a list of target hosts (blank lines and `#` comments ignored) |

Both `-hn` and `-l` can be used together in one run.

### Key Options

| Flag | Default | Description |
|------|---------|-------------|
| `-k <path>` | Auto-detected | Path to an existing public key to provision |
| `-kg <name>` | — | Generate a new key pair named `<name>` and use it |
| `-kt <type>` | `ed25519` | Key type for `-kg`: `ed25519`, `rsa`, or `ecdsa` |
| `-kp <passphrase>` | empty | Passphrase for the generated key |

### Connection Options

| Flag | Default | Description |
|------|---------|-------------|
| `-u <user>` | Current user | Remote username to provision the key for |

### Execution Options

| Flag | Default | Description |
|------|---------|-------------|
| `-parallel <N>` | `1` | Process N hosts concurrently |
| `-test` | off | Dry run with network: checks connectivity, no key copy |
| `-dry-test` | off | Dry run without network: prints plan only |
| `-confirm-on-mismatch` | off | Prompt before removing a conflicting host key |
| `-h` / `-help` | — | Show help and exit |

---

## Key Auto-Detection

If `-k` is not provided, the script scans `~/.ssh` for the best available public key in this order:

1. `~/.ssh/id_ed25519.pub`
2. `~/.ssh/id_rsa.pub`
3. `~/.ssh/id_ecdsa.pub`

The first one found is used. If none exist and `-kg` is not used, the script exits with an error.

---

## Key Generation (`-kg`)

| Type | Flag | Bits / Curve | Notes |
|------|------|-------------|-------|
| `ed25519` | `-kt ed25519` | N/A | Default — modern, fast, recommended |
| `rsa` | `-kt rsa` | 4096 | Wide compatibility with older systems |
| `ecdsa` | `-kt ecdsa` | 521 (nistp521) | Elliptic curve, strong and compact |

Generated key files are created at `~/.ssh/<name>` and `~/.ssh/<name>.pub`. The script exits if a key with that name already exists.

---

## Host Key Conflict Handling

When a host's SSH identity has changed (OS reinstall, new host keys), `ssh-copy-id` fails with:
```
WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!
```

The script detects this, removes the stale entry from `~/.ssh/known_hosts` via `ssh-keygen -R`, logs the action, and retries the copy automatically. The retry happens only once per host.

Use `-confirm-on-mismatch` to require approval before the old key is removed.

---

## Parallel Mode

With `-parallel N`, up to N hosts are processed simultaneously. Output from each host is buffered and printed as a complete block when that host finishes, keeping results readable even under high concurrency.

A semaphore limits active jobs to exactly N at a time — once a slot frees up, the next host is queued immediately.

---

## Example Runs

### Single host — auto-detect key, current user
```bash
./ssh-key-provision.sh -hn db-prod-01.example.com
```

---

### Single host with explicit user and key
```bash
./ssh-key-provision.sh -hn db-prod-01.example.com -u oracle -k ~/.ssh/id_ed25519.pub
```

---

### Bulk provisioning from a host list
```bash
./ssh-key-provision.sh -l prod_hosts.lst -u oracle
```

---

### Generate a new key and provision it in one step
```bash
./ssh-key-provision.sh -l prod_hosts.lst -u oracle -kg oracle_prod_2026 -kt ed25519
```
Generates `~/.ssh/oracle_prod_2026` and `~/.ssh/oracle_prod_2026.pub`, then provisions the public key to all hosts in the list.

---

### Generate a new RSA key with a passphrase
```bash
./ssh-key-provision.sh -hn db-prod-01.example.com -kg secure_key -kt rsa -kp "my passphrase"
```

---

### Dry run without network — check the plan
```bash
./ssh-key-provision.sh -l all_hosts.lst -u oracle -dry-test
```
Prints what would be done for every host. No network calls made.

---

### Dry run with network — check connectivity and plan
```bash
./ssh-key-provision.sh -l all_hosts.lst -u oracle -test
```
Connects to each host (SSH connectivity check only) and reports which are reachable. No key is copied.

---

### Parallel provisioning — 5 hosts at a time
```bash
./ssh-key-provision.sh -l all_hosts.lst -u oracle -parallel 5
```

---

### Parallel dry run — check reachability across 10 hosts at once
```bash
./ssh-key-provision.sh -l all_hosts.lst -u oracle -test -parallel 10
```

---

### Single host plus a list in one run
```bash
./ssh-key-provision.sh -hn emergency-host.example.com -l regular_hosts.lst -u oracle
```

---

### Require confirmation before resolving host key conflicts
```bash
./ssh-key-provision.sh -l prod_hosts.lst -u oracle -confirm-on-mismatch
```

---

## Example Output

### Normal run (sequential)

```
===== ssh-key-provision =====
User     : oracle
Key      : /home/oracle/.ssh/id_ed25519.pub
Parallel : 1

---
Host : db-prod-01.example.com
User : oracle
Key  : /home/oracle/.ssh/id_ed25519.pub

  If prompted for a password, enter the password for:
  >>> oracle@db-prod-01.example.com <<<

[COPIED]  db-prod-01.example.com: key successfully provisioned.
---
Host : db-prod-02.example.com
User : oracle
Key  : /home/oracle/.ssh/id_ed25519.pub

  If prompted for a password, enter the password for:
  >>> oracle@db-prod-02.example.com <<<

[EXISTS]  db-prod-02.example.com: key already present — no changes made.
---
Host : db-prod-03.example.com
User : oracle
Key  : /home/oracle/.ssh/id_ed25519.pub

  If prompted for a password, enter the password for:
  >>> oracle@db-prod-03.example.com <<<

[HOST KEY UPDATED] db-prod-03.example.com: stale host key removed from known_hosts, retrying...
[COPIED]  db-prod-03.example.com: key successfully provisioned.

=============================
Summary
=============================
  Keys copied     : 2
  Already existed : 1
  Host keys fixed : 1
  Failed          : 0
  Log             : /opt/scripts/ssh-key-provision/ssh_provision.log
```

---

### Dry run with network (`-test`)

```
===== ssh-key-provision =====
User     : oracle
Key      : /home/oracle/.ssh/id_ed25519.pub
Parallel : 1
Mode     : TEST (connectivity check, no copy)

---
Host : db-prod-01.example.com
  Connectivity check... reachable
[TEST] Would provision key to oracle@db-prod-01.example.com — no copy performed.
---
Host : db-test-01.example.com
  Connectivity check... unreachable
[TEST] Host not reachable: db-test-01.example.com
```

---

### Dry run without network (`-dry-test`)

```
---
Host : db-prod-01.example.com
[DRY-TEST] Would provision key to oracle@db-prod-01.example.com — no network call made.
---
Host : db-prod-02.example.com
[DRY-TEST] Would provision key to oracle@db-prod-02.example.com — no network call made.
```

---

### Parallel mode (`-parallel 3`)

```
[QUEUED] db-prod-01.example.com
[QUEUED] db-prod-02.example.com
[QUEUED] db-prod-03.example.com
---
Host : db-prod-01.example.com
...
[COPIED]  db-prod-01.example.com: key successfully provisioned.
---
Host : db-prod-02.example.com
...
[EXISTS]  db-prod-02.example.com: key already present — no changes made.
```
*(Each host's output prints as a complete block once that host finishes, preventing interleaving.)*

---

## Log File

The log file `ssh_provision.log` is created in the same directory as the script. Each run appends to it with a session header:

```
===== ssh-key-provision run started: 2026-03-19 10:05:00 =====
  User: oracle | Key: /home/oracle/.ssh/id_ed25519.pub | Parallel: 1

2026-03-19 10:05:02 | User: oracle | Target: oracle@db-prod-01.example.com | Key: /home/oracle/.ssh/id_ed25519.pub | Status: COPIED
2026-03-19 10:05:04 | User: oracle | Target: oracle@db-prod-02.example.com | Key: /home/oracle/.ssh/id_ed25519.pub | Status: ALREADY-EXISTS
2026-03-19 10:05:06 | User: oracle | Target: oracle@db-prod-03.example.com | Key: /home/oracle/.ssh/id_ed25519.pub | Status: HOST-KEY-REMOVED
2026-03-19 10:05:07 | User: oracle | Target: oracle@db-prod-03.example.com | Key: /home/oracle/.ssh/id_ed25519.pub | Status: COPIED
```

### Log Status Values

| Status | Meaning |
|--------|---------|
| `COPIED` | Key successfully provisioned |
| `ALREADY-EXISTS` | Key was already present, no change |
| `HOST-KEY-REMOVED` | Conflicting host key removed from known_hosts |
| `FAILED` | Connection or copy failed |
| `MISMATCH-SKIPPED` | Conflict detected but user declined to resolve |
| `TEST-REACHABLE` | Host reachable in test mode |
| `TEST-UNREACHABLE` | Host not reachable in test mode |
| `DRY-TEST` | Entry logged during dry-test run |

---

## Security Notes

### `-kp` Passphrase Visibility in Process List

When `-kp` is used, the passphrase is passed to `ssh-keygen` as the `-N` command-line argument. On Linux, command-line arguments are visible in the process list (`ps aux`) for the brief duration of key generation. Any user with permission to inspect processes on the local machine could read the passphrase during that window.

**Risk:** Low in practice — key generation is fast and the window is small — but in shared or multi-user environments the passphrase could be exposed.

**Safer alternative:** Omit `-kp` and let the script generate the key without a passphrase (the default). If a passphrase is required, generate the key manually with `ssh-keygen` first (which prompts interactively without exposing the value in the process list), then pass the public key path to this script with `-k`.

---

## Notes

- The log file is **appended** on each run — previous results are preserved
- The script accepts a bare positional hostname as a shorthand for `-hn`
- `-hn` and `-l` can be combined in a single run to cover both a one-off host and a full list
- In parallel mode, `flock` is used for safe concurrent log writes
- Host key conflict resolution (`ssh-keygen -R`) modifies the **local** `~/.ssh/known_hosts` only
