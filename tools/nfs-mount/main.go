package main

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"time"
)

func fail(format string, args ...interface{}) {
	fmt.Fprintf(os.Stderr, format+"\n", args...)
	os.Exit(1)
}

func resolveServer(server string) string {
	if ip := net.ParseIP(server); ip != nil {
		return server
	}
	ips, err := net.LookupIP(server)
	if err != nil {
		fail("cannot resolve NFS server %q: %v", server, err)
	}
	for _, ip := range ips {
		if v4 := ip.To4(); v4 != nil {
			return v4.String()
		}
	}
	if len(ips) > 0 {
		return ips[0].String()
	}
	fail("NFS server %q has no usable address", server)
	return ""
}

func mountData(addr, access, version string) string {
	data := "vers=" + version + ",addr=" + addr + ",proto=tcp,port=2049"
	if version == "3" {
		data += ",mountaddr=" + addr + ",mountvers=3,mountproto=tcp,nolock"
	}
	if access == "ro" {
		data += ",soft,timeo=50,retrans=2"
	}
	return data
}

// A per-profile advisory lock serializes manual and supervisor operations.
// The OS releases it even when a timed-out helper is killed.
func lockFile(path string, wait time.Duration) (*os.File, error) {
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	deadline := time.Now().Add(wait)
	for {
		err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return file, nil
		}
		if (err != syscall.EWOULDBLOCK && err != syscall.EINTR) || !time.Now().Before(deadline) {
			file.Close()
			return nil, err
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func runLocked(args []string) int {
	if len(args) < 2 {
		fail("usage: nfs-mount with-lock LOCKFILE COMMAND [ARGS...]")
	}
	lock, err := lockFile(args[0], 5*time.Second)
	if err != nil {
		fail("cannot acquire profile lock: %v", err)
	}
	defer lock.Close()
	cmd := exec.Command(args[1], args[2:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		if exitErr, ok := err.(*exec.ExitError); ok && exitErr.ExitCode() > 0 {
			return exitErr.ExitCode()
		}
		fmt.Fprintf(os.Stderr, "locked command failed: %v\n", err)
		return 1
	}
	return 0
}

func main() {
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "with-lock":
			os.Exit(runLocked(os.Args[2:]))
		case "detach", "unmount":
			if len(os.Args) != 3 || !strings.HasPrefix(os.Args[2], "/") {
				fail("usage: nfs-mount %s TARGET", os.Args[1])
			}
			// Direct syscall: avoid userspace mount-table lookup and canonicalization.
			// Writable NFS must use normal unmount, never forced or lazy detach.
			flags := 0
			if os.Args[1] == "detach" {
				flags = syscall.MNT_DETACH
			}
			if err := syscall.Unmount(os.Args[2], flags); err != nil {
				fail("%s failed for %s: %v", os.Args[1], os.Args[2], err)
			}
			return
		}
	}
	if len(os.Args) != 5 && len(os.Args) != 6 {
		fail("usage: nfs-mount SERVER REMOTE_PATH TARGET ro|rw [3|4]")
	}
	server, remote, target, access := os.Args[1], os.Args[2], os.Args[3], os.Args[4]
	if server == "" || !strings.HasPrefix(remote, "/") || target == "" {
		fail("invalid NFS mount arguments")
	}
	if access != "ro" && access != "rw" {
		fail("access must be ro or rw")
	}

	version := "4"
	if len(os.Args) == 6 {
		version = os.Args[5]
	}
	if version != "3" && version != "4" {
		fail("NFS version must be 3 or 4")
	}

	addr := resolveServer(server)
	flags := uintptr(0)
	if access == "ro" {
		flags |= syscall.MS_RDONLY
	}

	// webOS kernels provide the NFS/NFS4 filesystem but LG does not ship
	// mount.nfs. Supplying the NFS-specific mount data here lets us invoke
	// mount(2) directly without any external userspace helper.
	data := mountData(addr, access, version)
	fsType := "nfs4"
	if version == "3" {
		fsType = "nfs"
	}
	source := server + ":" + remote
	if err := syscall.Mount(source, target, fsType, flags, data); err != nil {
		fail("NFSv%s mount failed for %s at %s: %v", version, source, target, err)
	}
}
