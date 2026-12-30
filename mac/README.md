# SLM Optimizations for Mac

Same look as the Windows version, but made for macOS 13 and newer, on Apple and Intel chips.

- `bash mac/build.sh` tests and builds everything on a Mac; the result is `mac/build/SLM-Optimizations-Mac.dmg`.
- `mac/github/mac.yml` belongs in `.github/workflows/mac.yml`; GitHub then does the same on one of its Macs.
- Put `SLM-Optimizations-Mac.dmg` and `mac-update.txt` in the same release as the Windows files. The Windows app always looks at the newest release, so a release with only Mac files would hide its updates.
