# FreeRDP Windows builds

- Build only the official FreeRDP Git source on native x64 Windows with MSVC, Ninja and the pinned vcpkg registry.
- Preserve FreeRDP's protocol implementation, authentication behavior and security defaults. A source compatibility patch needs its own file, upstream reference and explanation.
- Keep the three modes on the shared scripts. Use the manifests and checks in `config/` when changing options or dependency features.
- Review a dependency bump in a pull request. For LGPL dependencies, update the corresponding source lock and validate the relink package before publishing.
- Use `scripts/build.ps1` and `scripts/package.ps1` on Windows with the selected mode. Run actionlint and the PowerShell parser after editing workflows or scripts.
- A build passes only when the binary reports the required features and the required tests run. Record environment-specific and remote-session checks accurately.
- Keep credentials, real server addresses and private acceptance logs out of the repository. Test connections only against explicitly authorized systems. Preserve existing Git history and release assets.
