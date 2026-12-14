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
		want   string
	}{
		{
			name:   "read only uses bounded retries",
			access: "ro",
			want:   "vers=4,addr=192.0.2.10,proto=tcp,port=2049,soft,timeo=50,retrans=2",
		},
		{
			name:   "read write keeps kernel hard mount defaults",
			access: "rw",
			want:   "vers=4,addr=192.0.2.10,proto=tcp,port=2049",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := mountData("192.0.2.10", tt.access)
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
