/**
 * Tangbao's UI vocabulary lives here so every future page speaks the same
 * visual language. Values are deliberately semantic rather than page-specific.
 */

export type AppRoute = 'onboarding' | 'chat' | 'settings';

export interface TangbaoPalette {
  readonly background: string;
  readonly surface: string;
  readonly surfaceMuted: string;
  readonly primary: string;
  readonly primarySoft: string;
  readonly accent: string;
  readonly textPrimary: string;
  readonly textSecondary: string;
  readonly outline: string;
  readonly ribbon: string;
}

export interface TangbaoSpacingTokens {
  readonly xs: number;
  readonly sm: number;
  readonly md: number;
  readonly lg: number;
  readonly xl: number;
  readonly xxl: number;
  readonly hero: number;
}

export interface TangbaoRadiusTokens {
  readonly chip: number;
  readonly card: number;
  readonly large: number;
  readonly pill: number;
}

export interface TangbaoTypeTokens {
  readonly caption: number;
  readonly label: number;
  readonly body: number;
  readonly title: number;
  readonly display: number;
}

export interface TangbaoMotionTokens {
  readonly ribbonDuration: number;
  readonly pageDuration: number;
}

/**
 * Layout values that preserve a comfortable one-handed target even when text
 * follows the system's accessibility scale.
 */
export interface TangbaoControlTokens {
  readonly minimumTouchTarget: number;
  readonly compactTouchTarget: number;
  readonly contentMaxWidth: number;
}

export interface TangbaoTokenSet {
  readonly space: TangbaoSpacingTokens;
  readonly radius: TangbaoRadiusTokens;
  readonly type: TangbaoTypeTokens;
  readonly motion: TangbaoMotionTokens;
  readonly control: TangbaoControlTokens;
}

export const LIGHT_PALETTE: TangbaoPalette = {
  background: '#FAF9FF',
  surface: '#FFFFFF',
  surfaceMuted: '#F0EEFA',
  primary: '#6554C8',
  primarySoft: '#E7E3FF',
  accent: '#BD3156',
  textPrimary: '#1E1B2D',
  textSecondary: '#5F6274',
  outline: '#C9C5D7',
  ribbon: '#A59AF0'
};

export const DARK_PALETTE: TangbaoPalette = {
  background: '#12111A',
  surface: '#1D1B26',
  surfaceMuted: '#292638',
  primary: '#B9B0FF',
  primarySoft: '#39335D',
  accent: '#FF9BAE',
  textPrimary: '#FAF8FF',
  textSecondary: '#C5C0D0',
  outline: '#4A4557',
  ribbon: '#D1C9FF'
};

export const TangbaoTokens: TangbaoTokenSet = {
  space: {
    xs: 4,
    sm: 8,
    md: 12,
    lg: 16,
    xl: 24,
    xxl: 32,
    hero: 48
  },
  radius: {
    chip: 12,
    card: 20,
    large: 28,
    pill: 999
  },
  type: {
    caption: 12,
    label: 14,
    body: 16,
    title: 22,
    display: 34
  },
  motion: {
    ribbonDuration: 1500,
    pageDuration: 220
  },
  control: {
    minimumTouchTarget: 48,
    compactTouchTarget: 40,
    contentMaxWidth: 720
  }
};

export function resolveTangbaoPalette(isDark: boolean): TangbaoPalette {
  return isDark ? DARK_PALETTE : LIGHT_PALETTE;
}

export function scaledTextSize(baseSize: number, systemFontScale: number): number {
  // Keep the platform preference intact in both directions, while bounding
  // an extreme value to a layout range every page can honour without clipping.
  const safeScale = Math.max(0.85, Math.min(systemFontScale, 2));
  return baseSize * safeScale;
}
