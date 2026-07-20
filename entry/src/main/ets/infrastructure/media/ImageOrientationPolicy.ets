/** Map the documented HarmonyOS EXIF orientation result to the domain value. */
export function parseImageOrientation(value: string): number | undefined {
  const normalized = value.trim().toLowerCase();
  if (/^[1-8]$/.test(normalized)) {
    return Number.parseInt(normalized, 10);
  }
  switch (normalized) {
    case 'top-left':
      return 1;
    case 'top-right':
      return 2;
    case 'bottom-right':
      return 3;
    case 'bottom-left':
      return 4;
    case 'left-top':
      return 5;
    case 'right-top':
      return 6;
    case 'right-bottom':
      return 7;
    case 'left-bottom':
      return 8;
    default:
      return undefined;
  }
}
