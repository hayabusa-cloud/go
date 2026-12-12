# Atomix Go releases

## Supported versions

Both `atomix` and `lfq` target Go 1.27.x. Daily CI selects the latest stable patch of Go 1.27 and the two newest stable lines at or above it. Each line appears once. Go 1.26 and earlier receive no new builds.

| Newest stable Go | Atomix Go targets |
| --- | --- |
| 1.27 | 1.27.x |
| 1.28 | 1.28.x, 1.27.x |
| 1.29 | 1.29.x, 1.28.x, 1.27.x |
| 1.30 | 1.30.x, 1.29.x, 1.27.x |

After Go 1.27 leaves [upstream support](https://go.dev/doc/devel/release#policy), CI keeps using its last stable patch from the [Go release archive](https://go.dev/dl/?mode=json&include=all).

`recipe.json` sets the baseline and pins the patch base. Each target uses its matching stock Go patch as the [bootstrap](https://go.dev/doc/install/source#go14) on all platforms. A new upstream patch only changes the build identity for that line. New stable lines enter the plan automatically.

## Validation and publication

Refresh the `atomix` development branch in a pull request when adopting a new Go line or an upstream fix. Set `.github/upstream-version` to the upstream tag in that change. Every pull request to `atomix` uses the matching stock Go patch to regenerate SSA and compare the entire `src/cmd/compile` tree with the proposed merge, even for a published release.

CI applies `atomix.patch` to upstream tags and regenerates SSA. Tags and toolchain versions use `goX.Y.Z-atomix.<recipe digest>` to distinguish build caches. The digest covers the resolved bootstrap, build inputs and automation, excluding docs and tests.

Linux amd64, Linux arm64, and macOS arm64 build from one source archive, run compiler tests, and verify native intrinsics and identity constant folding without fallback calls.

Releases target a GitHub-signed commit matching the tested tree. Drafts resume on retry and publish after every asset verifies. Published releases are immutable. Only the newest stable target can receive GitHub’s `Latest` label. Pull requests never publish.

From the repository root, run these commands with the stock Go patch you want to build.

```sh
export GOWORK=off GOTOOLCHAIN=local
go -C .github/release test -race -timeout 120s ./...
go -C .github/release vet ./...
go -C .github/release run . prepare -version "$(go env GOVERSION)" -out /tmp/atomix-candidate
```

Use a fresh candidate directory. `-offline` uses fetched tags. After patch or bootstrap changes, prepare each selected version and run compiler and intrinsic checks.
