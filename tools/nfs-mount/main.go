package main

import (
	"fmt"
	"net"
	"os"
	"strings"
	"syscall"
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

func main() {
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
