# CI calls the shared rust-ci.yml; "make ci" runs the same checks locally.

CARGO ?= cargo

.PHONY: all build ci fmt fmt-check clippy test test-hw windows-check doc clean deb release tag release-notes

all: build

build:
	$(CARGO) build --workspace --all-targets

# What CI runs.  Keep this the whole of it.
ci: fmt-check clippy test

fmt:
	$(CARGO) fmt --all

fmt-check:
	$(CARGO) fmt --all -- --check

clippy:
	$(CARGO) clippy --workspace --all-targets -- -D warnings

# Everything that runs without root or a stick.
test:
	$(CARGO) test --workspace

# The library and the temper CLI for Windows, built from Linux: cross-
# compiled with mingw-w64, linted, and tested under wine.  Under wine
# hidapi cannot list devices, so only tests that need no stick run;
# CI also tests natively on Windows.  Needs the x86_64-pc-windows-gnu
# target (rustup target add), gcc-mingw-w64-x86-64 and wine.
WINDOWS_TARGET := x86_64-pc-windows-gnu
WINDOWS_PACKAGES := -p temper-hid -p temper-hid-cli
windows-check:
	$(CARGO) clippy $(WINDOWS_PACKAGES) --all-targets --target $(WINDOWS_TARGET) -- -D warnings
	CARGO_TARGET_X86_64_PC_WINDOWS_GNU_RUNNER=wine \
	    $(CARGO) test $(WINDOWS_PACKAGES) --target $(WINDOWS_TARGET)

# The tests that need the attached stick.  The test binaries run under
# sudo.  Never run in CI.
test-hw: build
	$(CARGO) test --workspace --config "target.'cfg(unix)'.runner = 'sudo'" -- --ignored

doc:
	$(CARGO) doc --workspace --no-deps

clean:
	$(CARGO) clean

# Requires cargo-deb: cargo install cargo-deb
# The temper package, from temper-hid-cli.  Its version is the binary's
# own (build.rs, rerun here so the stamp sees edits not yet committed):
# a clean build on its release tag takes the changelog's version, as
# CI does; anything else is a snapshot that sorts after the release
# before it and before the next, so two builds of different code never
# share a version.
deb:
	touch crates/temper-hid-cli/build.rs
	$(CARGO) build --release --workspace
	@v=$$(./target/release/temper --version | awk '{print $$2}'); \
	case "$$v" in \
	  *git*) $(CARGO) deb -p temper-hid-cli --no-build -q --deb-version "$$v-1" ;; \
	  *)     $(CARGO) deb -p temper-hid-cli --no-build -q ;; \
	esac

# Cut a release: one version, in Cargo.toml and the changelog, committed
# on a branch for a pull request, since main takes changes only through
# one.  Refuses a dirty tree, so the commit holds exactly what was
# built.  `make tag` tags it once merged.  See RELEASING.md.
VERSION ?= $(shell sed -n '0,/^version = "\(.*\)"/s//\1/p' Cargo.toml)

release:
	@echo "$(VERSION)" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$$' || \
	    { echo "VERSION must be x.y.z, not $(VERSION)" >&2; exit 2; }
	@test -z "$$(git status --porcelain)" || { echo "the tree is dirty" >&2; exit 2; }
	@git rev-parse -q --verify "refs/tags/v$(VERSION)" >/dev/null && \
	    { echo "v$(VERSION) already exists" >&2; exit 2; } || true
	sed -i '0,/^version = ".*"/s//version = "$(VERSION)"/' Cargo.toml
	sed -i 's/^\(temper-hid = {.*version = "\)[^"]*"/\1$(VERSION)"/' Cargo.toml
	@head -1 packaging/debian/changelog | grep -q "($(VERSION)-1)" || { \
	    printf '%s\n\n  * \n\n -- %s  %s\n\n%s\n' \
	        'temper ($(VERSION)-1) unstable; urgency=low' \
	        'Christopher Hoover <ch@murgatroid.com>' \
	        "$$(date -R)" \
	        "$$(cat packaging/debian/changelog)" > packaging/debian/changelog.new && \
	    mv packaging/debian/changelog.new packaging/debian/changelog && \
	    $${EDITOR:-vi} packaging/debian/changelog; }
	$(CARGO) build --workspace
	git switch -c "release-$(VERSION)"
	git add Cargo.toml Cargo.lock packaging/debian/changelog
	git commit -m "Release $(VERSION)"
	@echo "Committed on release-$(VERSION).  Open a pull request, rebase-merge it,"
	@echo "then on an up-to-date main: make tag VERSION=$(VERSION)"

# Tag the merged release commit.  A rebase merge gives the commit a new
# hash, so the tag is made only after the merge, on main's head, and
# only if that head is the release commit.
tag:
	@test -z "$$(git status --porcelain)" || { echo "the tree is dirty" >&2; exit 2; }
	git fetch origin
	@test "$$(git rev-parse HEAD)" = "$$(git rev-parse origin/main)" || \
	    { echo "HEAD is not origin/main; git switch main && git pull" >&2; exit 2; }
	@test "$$(git log -1 --format=%s)" = "Release $(VERSION)" || \
	    { echo "HEAD is not the Release $(VERSION) commit" >&2; exit 2; }
	git tag -a "v$(VERSION)" -m "Release $(VERSION)"
	@echo "Tagged v$(VERSION).  Push to build and publish:"
	@echo "    git push origin v$(VERSION)"

# The GitHub release's notes, from the newest changelog entry.
release-notes:
	@./packaging/release-notes.sh
