# Runs tests/run.sh in throwaway Ubuntu, Debian and Arch containers (rootless podman).
# The project is mounted read-only. Arch is rebuilt each time: a cached
# pacman -Syu layer goes stale and its package versions vanish from mirrors.
UBUNTU := ansible-public-test-ubuntu
DEBIAN := ansible-public-test-debian
ARCH := ansible-public-test-arch

.PHONY: test test-ubuntu test-debian test-arch

test: test-ubuntu test-debian test-arch

test-ubuntu:
	podman build -q -t $(UBUNTU) -f tests/Containerfile.ubuntu tests
	podman rm -f $(UBUNTU) >/dev/null 2>&1 || true
	podman run -d --rm --name $(UBUNTU) --systemd=always -v $(CURDIR):/src:ro $(UBUNTU) >/dev/null
	podman exec $(UBUNTU) systemctl is-system-running --wait >/dev/null || true
	podman exec -u tester -e HOME=/home/tester -w /home/tester $(UBUNTU) bash /src/tests/run.sh ubuntu; \
	  rc=$$?; podman stop -t 1 $(UBUNTU) >/dev/null; exit $$rc

test-debian:
	podman build -q -t $(DEBIAN) -f tests/Containerfile.debian tests
	podman rm -f $(DEBIAN) >/dev/null 2>&1 || true
	podman run -d --rm --name $(DEBIAN) --systemd=always -v $(CURDIR):/src:ro $(DEBIAN) >/dev/null
	podman exec $(DEBIAN) systemctl is-system-running --wait >/dev/null || true
	podman exec -u tester -e HOME=/home/tester -w /home/tester $(DEBIAN) bash /src/tests/run.sh debian; \
	  rc=$$?; podman stop -t 1 $(DEBIAN) >/dev/null; exit $$rc

test-arch:
	podman build -q --no-cache -t $(ARCH) -f tests/Containerfile.arch tests
	podman run --rm -v $(CURDIR):/src:ro $(ARCH) bash /src/tests/run.sh arch
