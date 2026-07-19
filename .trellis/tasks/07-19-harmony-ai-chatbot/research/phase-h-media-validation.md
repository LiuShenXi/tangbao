# Phase H media validation limitations

## Automated evidence

- `scripts/build.ps1 -Task domainTests` completed with 69 contract cases and
  successfully compiled/packaged `entry@ohosTest` on the API 24 toolchain.
- The Phase H subset covers the PhotoViewPicker/CameraPicker outcome mapping,
  four-image limit, cancellation, staging cleanup, EXIF 5/7 transforms,
  dimension/quality retries, 2 MiB rejection, alpha-to-PNG policy, thumbnails,
  attachment paths, v2-to-v3 migration, and full/thumbnail cleanup.
- A clean app build reached ArkTS compilation, but is presently blocked by an
  unrelated `ApplicationContainer` structural-typing error in the parallel
  local-usage integration. No HAP was available for installation after that
  clean build.

## Nova 14 validation still required

The API 24 emulator reports an online target, but this phase does not claim
runtime PhotoViewPicker or CameraPicker coverage. Validate on the nova 14
after the app build is restored:

1. Select 1--4 gallery images, cancel with no error UI, and confirm a fifth
   image cannot open the picker.
2. Capture a back-camera photo through CameraPicker with its pre-created
   sandbox save URI, cancel it, and then add another gallery image.
3. Exercise portrait/landscape JPEGs with EXIF orientations 5 and 7, a large
   photo, a transparent PNG, and a corrupt/unsupported file.
4. Confirm only session-contained normalized/thumbnail files remain, and that
   deleting a session removes both files without requesting broad media or
   camera permissions.
