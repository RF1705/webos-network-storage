package main

import (
	"path/filepath"
	"testing"
	"time"
)

func TestMountData(t *testing.T) {
	tests := []struct {
		name   string
		access string
		version string
		want   string
	}{
		{
			name:   "read only uses bounded retries",
			access: "ro",
			version: "4",
			want:   "vers=4,addr=192.0.2.10,proto=tcp,port=2049,soft,timeo=50,retrans=2",
		},
		{
			name:   "read write keeps kernel hard mount defaults",
			access: "rw",
			version: "4",
			want:   "vers=4,addr=192.0.2.10,proto=tcp,port=2049",
		},
		{
			name: "NFSv3 writable uses hard defaults and mountd",
			access: "rw",
			version: "3",
			want: "vers=3,addr=192.0.2.10,proto=tcp,port=2049,mountaddr=192.0.2.10,mountvers=3,mountproto=tcp,nolock",
		},
		{
			name: "NFSv3 read only uses bounded retries",
			access: "ro",
			version: "3",
			want: "vers=3,addr=192.0.2.10,proto=tcp,port=2049,mountaddr=192.0.2.10,mountvers=3,mountproto=tcp,nolock,soft,timeo=50,retrans=2",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := mountData("192.0.2.10", tt.access, tt.version)
			if got != tt.want {
				t.Fatalf("mountData() = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestProfileLock(t *testing.T) {
	path := filepath.Join(t.TempDir(), "profile.lock")
	first, err := lockFile(path, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	if second, err := lockFile(path, 0); err == nil {
		second.Close()
		first.Close()
		t.Fatal("concurrent lock unexpectedly succeeded")
	}
	first.Close()
	second, err := lockFile(path, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	second.Close()
}
