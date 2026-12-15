# IconServices cache override

macOS seals the system volume, so Safari, Finder, and other system apps cannot receive an icon by writing `Icon\\r`. Iconkeeper instead edits the per-user IconServices cache index and installs replacement bitmap units into the root-owned store. This uses private APIs and can break on macOS updates. Manual analysis and recovery notes are below.

## Locations

- User cache directory: `$(getconf DARWIN_USER_CACHE_DIR)com.apple.iconservices/`
  - `store.index` is the per-user index (mode 0600, owned by the user).
- Unit store: `/Library/Caches/com.apple.iconservices.store/<UUID>.isdata` (root-owned directory, units owned `_iconservices:admin`, mode 0644).
- Backups: `~/Library/Application Support/com.zeb.iconkeeper/IconServices Backups/<bundle id>.json`.

## Store index format (v11 observed on macOS 27)

- Header: five little-endian UInt32 values: version 11, one, record count, bucket count, heap bytes.
- Bucket table follows: `buckets` entries of two UInt32 (chain head offset, record size).
- Heap: `count * recSize` bytes, where `recSize = heap / count` (172 bytes on macOS 27, 152 on macOS 26). Bucket index is `(low64 ^ high64 of icon digest bytes) % buckets`. Chains are ascending offsets.
- Record fields: self offset, record size, 16-byte icon digest, next offset/size, active flag, duplicate 16-byte digest, three Float64 geometry values (min, width, height), UInt32 scale, 16-byte descriptor digest, 16-byte unit UUID, 40-byte validation token, then extra bytes. For newly appended records Iconkeeper uses the constant token: 16 zero bytes, 8 bytes of 0xFF, then UUID `04B370B7-9573-3078-A49C-8AB0C5BEF265`.
- Existing records for the app are patched in place to point at new unit UUIDs. Missing template records from the four icon descriptor sets are appended and marked active. Reapplying must reactivate existing records (the restore path sets appended records inactive).

## Unit format

- 48-byte little-endian header: UInt32 version 9, payload length, zero, scale; six Float32 (sizeW, sizeH, minW, minH, sizeW, sizeH); UInt32 flags; Float32 ratio.
- Flags `0x400201`: RGBA Float16 little-endian payload, ratio 1.2. Flags `0x200000`: premultiplied RGBA8 payload, ratio 1.0. Pixel size is round(size * scale) square, row-major top to bottom.
- Replacement units are rendered from the selected NSImage into an sRGB premultipliedLast CGContext, converted to Float16 when needed, and prefixed with the original unit's 48-byte header. The new UUID comes from `+[ISStoreUnit storeUnitWithData:] -UUID` (content hash).

## Runtime flow

1. Read index, compute app digests for the path, resolved path, and bundle identifier through ISBundleIcon and ISBundleIdentifierIcon.
2. Build replacement units into `/private/tmp/iconkeeper-units-<uid>/`.
3. Install units as root: sudo helper `install-units <dir>` when installed, otherwise one osascript admin prompt running bundled IconkeeperTool.
4. Save/merge backup JSON before changing the index.
5. SIGKILL iconservicesagent, atomically rewrite index (chmod 600), launchctl kickstart `gui/<uid>/com.apple.iconservices.iconservicesagent`, then `killall Dock`.

Restore matches records by digest and geometry, restores original unit UUIDs and active flags, deactivates appended records, removes the backup, and restarts the same services.

## Validation rules

- The sudo helper validates the install directory is exactly `/private/tmp/iconkeeper-units-<SUDO_USER uid>`, owned by the caller, not a symlink, and contains only regular `UUID.isdata` files.
- IconkeeperTool validates UUID filenames, refuses symlinks, copies units to the store, chowns `_iconservices:admin`, chmod 0644.

## Verification tips

NSWorkspace.icon(forFile:) may still show the original Safari icon even when the cache override works. Verify by rendering `ISBundleIcon` for the 128pt@2x descriptor (or by checking the Dock after restart). Backups from failed or stale overrides can remain; restore uses digests and geometry.
