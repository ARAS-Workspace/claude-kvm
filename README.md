# LibVNCClient build

> [!IMPORTANT]
> **Archive.** This branch built the LibVNCClient static library for the first generation of Claude KVM (`claude-kvm-daemon` 1.0.x, archived on [`archive/v2.0.12`](https://github.com/ARAS-Workspace/claude-kvm/tree/archive/v2.0.12)). It takes no further changes and its workflow no longer runs.

## What it built

`libvncclient.a` from [LibVNCServer 0.9.15](https://github.com/LibVNC/libvncserver/releases/tag/LibVNCServer-0.9.15): the client library only, static, arm64, macOS 14.0, with OpenSSL and zlib and without JPEG.

| Part            | Where                                                                                                                  |
|-----------------|------------------------------------------------------------------------------------------------------------------------|
| Build recipe    | [`vendor/libvnc/build.sh`](vendor/libvnc/build.sh)                                                                     |
| Swift bridge    | [`vendor/libvnc/CLibVNCClient`](vendor/libvnc/CLibVNCClient): the module map and its umbrella header                   |
| Workflow        | [`build-libvnc.yml`](.github/archive/libvnc-build/workflows/build-libvnc.yml), moved out of `.github/workflows`        |
| Last run        | [22122975416](https://github.com/ARAS-Workspace/claude-kvm/actions/runs/22122975416), tag `libvnc-v0.9.15`             |

## Where its output went

The workflow ran on a `libvnc-v*` tag or by hand, built the library on `macos-26`, and committed the result to the `daemon-tool` branch as `vendor/libvnc/prebuilt/`: the library, its headers, the module map and `CHECKSUM.sha256`. The daemon linked it from there.

The prebuilt that `claude-kvm-daemon` 1.0.2 links is in the [`daemon-v1.0.2`](https://github.com/ARAS-Workspace/claude-kvm/tree/daemon-v1.0.2/vendor/libvnc/prebuilt) tree:

```
37fbd624623dcc602e306d719e72474734fa0509a8f42375f9e51ccf8e0d93a5  libvncclient.a
```

## Licence

LibVNCServer and LibVNCClient are under the [GNU GPL 2.0](https://github.com/LibVNC/libvncserver/blob/LibVNCServer-0.9.15/COPYING). This branch holds no part of their source: the build recipe downloads it.
