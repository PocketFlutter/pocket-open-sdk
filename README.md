# Pocket Flutter Host Open SDK (0.1.50)

Precompiled Flutter host SDK packages and native rendering runtimes for embedding PocketJS guests.

## Supported Platforms

- **Android**: `arm64-v8a` (`libpocket_flutter.so`)
- **iOS**: 15.0+ `arm64` device & `arm64` simulator (`PocketFlutter.xcframework`)
- **macOS**: 12.0+ `arm64` (`libpocket_flutter.a`)
- **Windows**: x64 (`pocket_flutter.dll`)
- **Linux**: x86_64 (`libpocket_flutter.so`)

Runtime Bytecode ABI: `quickjs-bytecode-v1:5ab2246bcbd64b9d66e396043be05c2f77e7a6ab78e3125c56f8a1f62019a021`

## Integration (`pubspec.yaml`)

### Option A: Git dependency (`sdk-v0.1.50`)

```yaml
dependencies:
  pocket_sdk:
    git:
      url: https://github.com/PocketFlutter/pocket-open-sdk.git
      path: sdk
      ref: sdk-v0.1.50
```

### Option B: Extracted release archive (`path:`)

```yaml
dependencies:
  pocket_sdk:
    path: /path/to/pocket-flutter-open-sdk/sdk
```
