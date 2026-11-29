# LibVNCClientKit

Pre-built static libraries of [LibVNCClient](https://github.com/ARAS-Workspace/libvncserver) for macOS arm64, macOS 15.0 or later: `libvncclient.a` and the OpenSSL it was compiled against, `libssl.a` and `libcrypto.a`. The headers are in `include/`; `module.modulemap` lets Swift `import CLibVNCClient`.

**Source**: Built from the `main` branch via the [Release macOS workflow](https://github.com/ARAS-Workspace/libvncserver/actions/runs/46303373340), published as [mac-v0.9.15+ClaudeKVM.Patch.2](https://github.com/ARAS-Workspace/libvncserver/releases/tag/mac-v0.9.15%2BClaudeKVM.Patch.2). The same details are recorded in `SOURCE`, and `VERSIONS` names what the archive was built from: LibVNCServer 0.9.15 and OpenSSL 3.5.9.

**Licences**: each project's own files, as it ships them. LibVNCServer's are `COPYING` and `AUTHORS`; OpenSSL's are `LICENSE-OPENSSL` (its `LICENSE.txt`) and `AUTHORS-OPENSSL` (its `AUTHORS.md`). `NOTICE` says which library each belongs to.

OpenSSL travels with the library so that the daemon links the OpenSSL its VNC client was compiled against, and none from the build machine. Its legacy provider, which holds the DES of classic VNC authentication, is part of `libcrypto.a`: the daemon reads no OpenSSL file at run time.

### Verify checksum

```bash
(cd Libraries/LibVNCClientKit && shasum -a 256 -c CHECKSUM.sha256)
```

Expected output: one `OK` line for each of the seventeen files of the release archive, the three libraries among them:

```
libcrypto.a: OK
libssl.a: OK
libvncclient.a: OK
```

The paths inside `CHECKSUM.sha256` are relative to this directory, so `shasum -c` has to run from here; the subshell keeps your own working directory where it was. `CHECKSUM.sha256` comes from the release archive and covers every other file of it; `README.md`, `NOTICE` and `SOURCE` are written here and are not in it.

### Update

`DISTRIBUTION.md` of the fork describes a release round and how it is taken:

```bash
V=0.9.15+ClaudeKVM.Patch.2
gh release download "mac-v$V" --repo ARAS-Workspace/libvncserver --dir /tmp/libvnc
(cd /tmp/libvnc && shasum -a 256 -c checksums.txt)
tar -xzf /tmp/libvnc/*.tar.gz -C Libraries/LibVNCClientKit/
(cd Libraries/LibVNCClientKit && shasum -a 256 -c CHECKSUM.sha256)
```

Then `SOURCE` and this file name the new release and its workflow run.
