# Architecture

## Components

```text
TV web application
        |
        | Luna service calls
        v
network-storage Luna service
        |
        | execFile with fixed operations and validated profile IDs
        v
privileged network-storage helper
        |
        +-- NFS: kernel mount
        +-- SMB: rclone/FUSE
        +-- bind mounts into selected app jails
```

The application and service are packaged in one IPK. On first launch, the UI
uses the rooted Homebrew Channel's `elevateService` method for the fixed service
ID `com.rf1705.networkstorage.service`. After elevation, the service installs
the packaged helper binaries under `/var/lib/webosbrew/network-storage/bin`.
The UI never constructs or executes arbitrary root commands.

## Mount model

Each profile has one host mount:

```text
/media/developer/network-storage/<mount-name>
```

For every selected application, the same absolute path is bind-mounted below
its jail:

```text
/var/palm/jail/<app-id>/media/developer/network-storage/<mount-name>
```

Applications can therefore use a stable path. Missing jails are skipped rather
than created blindly; jail discovery and app lifecycle monitoring require
hardware verification before they become a background service.

## Profile and secret separation

General profile data lives in `profiles/<id>.conf`. SMB secrets live in
`credentials/<id>.conf`. The helper:

- accepts only profile IDs matching `[a-z0-9][a-z0-9_-]*`;
- reads values as data and never sources or evaluates configuration files;
- rejects unknown and duplicate keys;
- validates servers, mount names, protocols, booleans, NFS versions, and app
  IDs before invoking a system command;
- requires mode `0600` for profiles and credential files on the TV;
- never passes passwords on the command line;
- creates generated rclone configuration with mode `0600`.

The clear password arrives in the private service request and is sent to
`rclone obscure -` through stdin. It is not placed in a command line or log.
Only the obscured value is written to the root-only credential file. The
rclone-obscured password is reversible and only protects against accidental
plain-text disclosure; a user with root access can recover it.

## Mount behavior

Read-only is the default and examples enable it explicitly. Writable mounts
require `READ_ONLY=false`.

SMB uses small buffers and disables the VFS cache to limit storage and memory
use on the TV. The helper maps webOS' existing `fusermount` to the
`fusermount3` name expected by rclone, and creates shared mount paths with
traverse/read permissions for the unprivileged target application. NFS uses
TCP with bounded retries for read-only profiles and hard mounts for writable profiles. NFSv3 is selectable per profile and uses mountd v3 with nolock; NFSv4 remains the default. Mount presence is checked via /proc/self/mountinfo instead of network filesystem stat calls. Unmounting first removes all profile bind mounts
and then the host mount.

The actual mount and jail exposure cannot run in Developer Mode alone. Both
kernel NFS mounts and bind mounts into another application's jail require root
mount privileges. The UI itself remains unprivileged; only its narrowly scoped
service is elevated.

## Startup and reconnect

The root service installs one `run-parts` hook at
`/var/lib/webosbrew/init.d/webos-network-storage`. It starts the helper's
supervision loop once per boot. Every 30 seconds the loop checks profiles with
`AUTO_CONNECT=true` and remounts those whose mount point disappeared.
A manual disconnect pauses that profile for the current boot. Unmounting
checks the mount table after each operation and reports failures instead of
claiming success while a mount is still present.

Hardware validation is still required for the exact jail lifecycle on the
target webOS 6.5 TV. Missing jails are intentionally skipped; reconnecting or
selecting **Verbinden** exposes the mount again once a jail exists.

### Disconnect and recovery

Mount detection reads /proc/self/mountinfo without accessing network filesystems. Disconnect removes matching jail mounts (including stale binds) before the main mount and verifies the result. Read-only NFS uses a direct lazy-unmount syscall; writable mounts are not lazily detached. Per-profile kernel file locks serialize the supervisor and interactive mount operations. A manual disconnect pauses reconnect for the remainder of the current boot unless explicitly mounted again. The saved AUTO_CONNECT preference is unchanged. The service updates its persistent helper copies on first use after an IPK update, and terminates timed-out interactive helper process groups without waiting indefinitely for kernel I/O.

### Jail mount reconciliation

The supervisor resolves mount visibility by walking the kernel mount tree using parent IDs. A bind is created only after the jail's developer mount is present; a covered legacy bind does not prevent a new visible bind. The supervisor watches the local mount table once per second, reconciling on change even for manually connected profiles. An unchanged table does not trigger repeated profile validation. NAS reconnect attempts and retries of failed operations remain on a 30-second cycle. Reachable legacy binds are removed when the jail developer mount is absent. A disconnect removes reachable managed mounts and reports hidden mounts that cannot be addressed safely. Pending cleanup retries after jail teardown; a reboot may be necessary if webOS never uncovers the old mount. System-owned jail parents are never detached by this service. Writable NFS uses a direct normal unmount syscall, not a forced or lazy detach. The mount status differentiates host connection, hidden jail mounts and status errors. A first app launch can still race jail creation and the next polling pass.
