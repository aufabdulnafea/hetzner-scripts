# storagebox.sh

Mounts a Hetzner Storage Box on Ubuntu over SSHFS (SSH, port 23). You can mount the whole box,
one folder of it, or a sub-account. A mount can be temporary or come back after every reboot.

## First-time setup

1. In the Hetzner Console, turn on **SSH support** and **External reachability** for the account.
2. Put the account password into `.env` (only needed once, to upload the SSH key):
   ```bash
   SB_USER="${SB_USER:-u751794}"
   SB_PASSWORD="${SB_PASSWORD:-your-password}"
   ```
3. Run setup:
   ```bash
   ./storagebox.sh setup
   ```
   It installs `sshfs`/`sshpass`, creates and uploads the SSH key if needed, tests the login,
   and adds the mount to `/etc/fstab` so it survives reboots.
4. Remove `SB_PASSWORD` from `.env` afterwards. The key is enough from then on.

## The three ways to mount

| What | Command | Mounted at (default) |
|---|---|---|
| Whole box | `./storagebox.sh setup` | `~/storagebox` |
| One folder | `./storagebox.sh setup projects` | `~/storagebox-projects` |
| One folder, own path | `./storagebox.sh setup projects ~/ubuntu` | `~/ubuntu` |
| Sub-account | `SB_USER=u751794-sub1 SB_PASSWORD='sub-pass' ./storagebox.sh setup` | `~/storagebox-sub1` |

- **One folder:** the folder is created on the box if it does not exist. Its path is relative to the
  box's home folder; use `a/b` for nested folders. The main account can still see everything.
- **Sub-account:** create it in the Hetzner Console (Storage Box → Sub-accounts) with a base directory.
  It can only see that folder, so don't pass a folder name. Each sub-account has its own password,
  and its key must be uploaded separately (`setup` does this).

**Size limits:** Storage Boxes have no per-folder or per-sub-account quota. A folder or sub-account
can use the whole box.

## Commands

| Command | Does |
|---|---|
| `setup [folder] [mount_point]` | Everything above. Safe to re-run |
| `mount [folder] [mount_point]` | Mount now, until reboot or logout |
| `umount [mount_point]` | Unmount |
| `status [mount_point]` | Show if mounted, disk usage, and if it mounts at boot |
| `persist [folder] [mount_point]` | Only add the `/etc/fstab` entry (mount at boot) |
| `unpersist [mount_point]` | Remove the `/etc/fstab` entry and unmount |
| `install-key` | Upload the SSH key using `SB_PASSWORD` |
| `ssh` | Open a shell on the box (`ls`, `mkdir`, `du`, ...) |

When you used a custom mount point, pass the same path to `umount`, `status` and `unpersist`.
For a sub-account, put `SB_USER=u751794-sub1` in front of every command.

## Settings (`.env` or command line)

| Variable | Default |
|---|---|
| `SB_USER` | `u751794` |
| `SB_HOST` | `$SB_USER.your-storagebox.de` |
| `SB_PORT` | `23` |
| `SB_KEY` | `~/.ssh/id_ed25519_hetzner_storage_box` |
| `SB_PASSWORD` | empty, only for `install-key` / first `setup` |

A value given on the command line (`SB_USER=... ./storagebox.sh ...`) wins over `.env`.

## How mounting at boot works

`persist`/`setup` adds two lines to `/etc/fstab`: a `# storagebox.sh <mount_point>` marker and an
sshfs entry with `x-systemd.automount,nofail`. The box mounts the first time you open the folder,
and boot never waits for or fails on the network. Before every change the script saves
`/etc/fstab.bak.<date>`. If the new fstab fails `findmnt --verify`, the script restores the backup
and prints the errors.

## Troubleshooting

- **`Too many authentication failures`:** you ran `ssh` by hand without `-o IdentitiesOnly=yes`.
  Use `./storagebox.sh ssh`.
- **`Key login still fails`:** check SSH support and External reachability in the Console, and that
  `SB_USER` matches the account the key was uploaded to.
- **Folder looks empty or hangs:** run `./storagebox.sh status <mount_point>`, then `umount` and open it again.
- **Undo everything:** `./storagebox.sh unpersist <mount_point>`, or restore a `/etc/fstab.bak.*` file.
