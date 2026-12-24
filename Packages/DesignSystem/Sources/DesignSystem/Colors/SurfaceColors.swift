public enum SurfaceColors {
  public static let incomingBubble = ColorToken(
    SysColors.onPrimary.light, dark: SysColors.surfaceVariant.dark)
  public static let listRow = ColorToken(SysColors.onPrimary.light, dark: SysColors.surface.dark)
  public static let secondaryText = ColorToken(
    SysColors.textSecondary.light, dark: SysColors.onSurfaceVariant.dark)
  public static let accent = ColorToken(
    SysColors.primary.light, dark: SysColors.inversePrimary.light)
  public static let tintedButton = ColorToken(
    SysColors.primary.light, dark: SysColors.onPrimary.dark)
  public static let waveformRest = ColorToken(SysColors.outline.light)
}
