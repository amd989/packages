# packages

Central package repository for my projects, served at
**https://packages.alejandro.md**.

One repository, one signing key, one source line on the user's machine, no
matter how many of my projects they install. Replaces the per-project
`gh-pages` repositories that each shipped their own key, their own source
file and their own setup scripts.

## How it fits together

```
          amd989/packages  (this repo)
          holds the repo config + R2 credentials
          the only writer of the index
                  ^
                  | repository_dispatch { repo, tag }
                  |
   +--------------+--------------+----------------+
   |              |              |                |
mariner3d/   amd989/        amd989/          amd989/
 mariner     unifi-gateway  lcd4linux-ax206  InfraFi  ...
   each builds its own artifacts and attaches
   them to its own GitHub Release
```

Project repositories never hold R2 credentials and never touch the index.
They build, they publish a GitHub Release, they send one dispatch. This
repository downloads the release assets, folds them into the right channel,
and syncs the result to Cloudflare R2.

Because artifacts are pulled from GitHub Releases rather than pushed, the
whole repository is reproducible from scratch. R2 is a cache of a derivable
artifact, never the only copy of a binary.

## Channels

| Channel | Path | Built with | Signed |
| --- | --- | --- | --- |
| apt | `/deb` | reprepro | yes, OpenPGP |
| dnf / yum | `/rpm` | createrepo_c | yes, OpenPGP |
| FreeBSD pkg | `/pkg` | `pkg repo` in a FreeBSD VM | no |
| OpenWrt opkg | `/openwrt/ipk` | `tools/mkopkg-index.sh` | yes, usign |
| OpenWrt apk | `/openwrt/apk` | apk-tools in a container | yes, EC key |

OpenWrt does not read OpenPGP, and a stock install refuses an unsigned feed,
so each OpenWrt feed has a key of its own: `opkg` (up to 24.10) checks
`Packages.sig` with usign, and `apk` (25.12 and later) checks an EC signature
inside `packages.adb`. Only the index is signed. It carries the hash of every
package, so the packages need no signature and no `--allow-untrusted`.

FreeBSD `pkg` also has its own key format, RSA fingerprints, and that channel
is still served unsigned. The setup script says so out loud rather than
leaving it implicit.

Two notes on what the per-project workflows got wrong and this one does not:

- They wrote a detached `.asc` next to each `.rpm`. `gpgcheck` reads the
  signature embedded in the rpm header, so those packages were effectively
  unsigned while the repo file claimed `gpgcheck=1`. Here `rpm --addsign`
  puts the signature where rpm looks for it, and `repomd.xml` is signed for
  `repo_gpgcheck=1`.
- They copied `.ipk` files into a directory with no `Packages` index, so
  `opkg update` against that feed could not work. The index is generated now.

## Layout

| Path | Purpose |
| --- | --- |
| `conf/distributions` | reprepro suites, architectures, signing key |
| `projects/*.json` | the registry of projects allowed to publish here |
| `keyring/` | the `alejandro-md-keyring` deb, for apt |
| `rpm/` | the `alejandro-md-release` rpm, for dnf |
| `tools/` | the opkg index generator, and the checks for published packages |
| `keys/` | public halves of the OpenWrt signing keys |
| `site/` | landing page and `setup.sh`, uploaded to the bucket root |
| `.github/workflows/publish.yaml` | the publisher |

Published layout:

```
packages.alejandro.md/
  index.html  setup.sh  gpg.key  openwrt-ipk.pub  openwrt-apk.pem
  deb/dists/{bookworm,trixie,stable}/main/binary-{amd64,arm64,armhf,armel}/
  deb/pool/main/...
  rpm/packages/  rpm/repodata/
  pkg/
  openwrt/ipk/  openwrt/apk/
```

`stable` exists because every per-project channel published its deb indices
under that codename, so every source file already on a user's machine asks
for it. New installs get the release-specific suite.

## Testing suites

A project can name `testing_suites` next to `suites` in its `projects/*.json`
(GameShell OS: `gameshell-testing` and `gameshell`). A GitHub pre-release of
that project goes to its testing suites, a full release to its suites, so
promoting a build is unticking "pre-release" on it. The weekly reconciliation
publishes its latest full release to `suites` and, when the newest
pre-release is newer, that one to `testing_suites`. `tools/resolve-targets.sh`
decides this; `tools/test-resolve-targets.sh` checks it with a pretend `gh`.
Projects without `testing_suites` publish exactly as before.

## Bootstrapping a machine

```
curl -fsSL https://packages.alejandro.md/setup.sh | sudo sh
```

One script, four package managers: it detects apt, dnf/yum, FreeBSD `pkg`,
and OpenWrt `opkg`/`apk`. On apt and dnf it installs a small release package
that then owns the source definition, so later changes to the repository
arrive as a normal package upgrade rather than another curl into a shell.
Those packages also retire the per-project sources and keyrings from the old
channels, which is what makes the migration silent.

## Adding a project

1. Add `projects/<name>.json`:

   ```json
   {
     "name": "readout",
     "repo": "amd989/readout",
     "suites": ["bookworm", "trixie", "stable"],
     "formats": ["deb", "rpm"]
   }
   ```

   `formats` selects the channels, and the publisher looks for `*.<format>`
   assets on the release. A dispatch is rejected unless its `repo` appears
   here, so this file is the access control list, not just configuration.

2. In that project's release workflow, after the release is published:

   ```yaml
   - name: Publish to packages.alejandro.md
     env:
       GH_TOKEN: ${{ secrets.PACKAGES_DISPATCH_TOKEN }}
     run: |
       gh api repos/amd989/packages/dispatches \
         -f event_type=publish \
         -F 'client_payload[repo]=${{ github.repository }}' \
         -F 'client_payload[tag]=${{ github.ref_name }}'
   ```

   `PACKAGES_DISPATCH_TOKEN` is a fine-grained PAT whose only grant is read
   and write on `amd989/packages`. The default `GITHUB_TOKEN` cannot dispatch
   across repositories.

3. Make the deb `Recommends: alejandro-md-keyring` and the rpm
   `Recommends: alejandro-md-release`, so the source and key are configured
   once by one package rather than duplicated per project. Recommends
   rather than Depends: an upgrade from an old per-project channel pulls
   the package in either way, but a hard dependency would stop someone
   from installing a downloaded `.deb` or `.rpm` on a machine without this
   repository configured.

Private project repositories additionally need a token here that can read
their releases; public ones work with the default `GITHUB_TOKEN`.

## Secrets

Set on this repository only:

| Secret | What it is |
| --- | --- |
| `R2_ACCOUNT_ID` | Cloudflare account id, used to build the S3 endpoint |
| `R2_ACCESS_KEY_ID` | R2 API token id, scoped to the two buckets below |
| `R2_SECRET_ACCESS_KEY` | R2 API token secret |
| `GPG_PRIVATE_KEY` | armored private key for `7802971A833983DD60CD4C1F68A66E3B0EA6F825` |
| `USIGN_PRIVATE_KEY` | usign private key for `keys/openwrt-ipk.pub`, no passphrase |
| `APK_PRIVATE_KEY` | PEM private key (EC, prime256v1) for `keys/openwrt-apk.pem`, no passphrase |

Buckets:

| Bucket | Visibility | Contents |
| --- | --- | --- |
| `packages` | public, bound to `packages.alejandro.md` | the served repository |
| `packages-state` | private | the reprepro database |

The old channels committed the reprepro database into the published
`gh-pages` branch, which made it public and is why one of those forks grew
to 2.58 GB. Here it lives in a private bucket and never reaches git.

The signing fingerprint is pinned in the workflow. If `GPG_PRIVATE_KEY` is
missing, or imports to any other key, the job fails rather than re-signing
the repository with something existing installs will reject. The
per-project workflows silently generated a throwaway RSA key in that case.

The OpenWrt keys are pinned by their public halves in `keys/`. If one of
those secrets is missing or does not match, that feed stays as it was last
published, every other channel is published, and the run fails at the end.

### Creating the OpenWrt keys

Once, on a machine with Docker and `gh`, from a checkout of this repository.
The private keys stay outside it:

```
mkdir -m 700 ~/openwrt-keys
docker run --rm -v ~/openwrt-keys:/k -w /k alpine:3.23 sh -ec '
  apk add -q signify openssl
  umask 077
  signify -G -n -c "packages.alejandro.md opkg" -p openwrt-ipk.pub -s openwrt-ipk.sec
  openssl ecparam -name prime256v1 -genkey -noout -out openwrt-apk.key
  openssl pkey -in openwrt-apk.key -pubout -out openwrt-apk.pem'

gh secret set USIGN_PRIVATE_KEY -R amd989/packages < ~/openwrt-keys/openwrt-ipk.sec
gh secret set APK_PRIVATE_KEY -R amd989/packages < ~/openwrt-keys/openwrt-apk.key

mkdir -p keys
install -m 644 ~/openwrt-keys/openwrt-ipk.pub ~/openwrt-keys/openwrt-apk.pem keys/
```

Commit `keys/`, back up the two private keys somewhere safe, then delete
`~/openwrt-keys`. GitHub does not give a secret back. Replacing a key later
means every router has to run `setup.sh` again.

## Running it

| Trigger | Effect |
| --- | --- |
| `repository_dispatch` | publish one project at one tag |
| `workflow_dispatch` | publish one project, or every project at its latest release |
| `workflow_dispatch` with `rebuild` | discard the reprepro state and rebuild from every project's releases |
| weekly cron | reconciliation, so a dropped or failed dispatch self-heals |

Publishes are serialized by a `concurrency` group. Two of them writing the
same reprepro database would corrupt it.

Deb uploads go pool first, then indices, then a pruning pass over the pool,
and rpm the same way with packages before `repodata`. A client that runs
`apt update` or `dnf makecache` partway through a publish sees a consistent
set either way, which is what avoids `Hash Sum mismatch`.

Cloudflare caches packages by name, so a published rpm is never replaced:

- `alejandro-md-release` and `alejandro-md-keyring` are built on every run, but
  a version that is already published is kept. If its content changed, the run
  says so and fails at the end. Raise `Release` in
  `rpm/alejandro-md-release.spec` or the number in `keyring/VERSION`.
- A project rpm that is already published is not signed again. Rebuilding a
  release under the same version does not replace it; release a new version.

Indexes, keys and `setup.sh` do change under a fixed name. They are uploaded
with `Cache-Control: no-cache`. A Cloudflare cache rule with its own edge TTL
would override that header, so none should match them. After the upload the run
downloads the indexes and the packages it published, and fails if Cloudflare
serves something else. It checks from one Cloudflare location only.

Each suite carries one version of each package per architecture. reprepro's
`Limit` field would keep more, but it needs 5.4.0 and Debian ships
`5.4.6+really5.3.2`, having reverted that feature, so the field is not
available to use. Older versions stay downloadable from the projects'
GitHub Releases.

The FreeBSD and apk steps only run when a target declares those formats, so
an ordinary deb-and-rpm publish does not pay for a VM boot or a container
pull.

## Recovery

If the state bucket is lost, run the workflow with `rebuild` checked. It
starts from an empty database and re-derives every suite from the projects'
GitHub Releases. The rpm, pkg and OpenWrt channels have no database at all
and are rebuilt from the releases on every run.

The only things not reproducible from elsewhere are the signing keys. The
OpenPGP key expires 2030-01-01; the OpenWrt keys do not expire.
