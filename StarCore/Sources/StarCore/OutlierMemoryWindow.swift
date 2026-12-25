/*
 Which frames hold their full outlier groups while the user browses.  Both clients (the mac gui and the daemon
 behind the desktop client) use these, so that they keep the same amount in memory.
 */
public enum OutlierMemoryWindow {
    /// Frames within this many of the one being looked at hold their full outlier groups.  At least 2, so the
    /// neighbours that a loaded frame's decision tree features read stay loaded.
    public static let radius = 3

    /// Groups are released only further away than this.
    public static let keepRadius = radius + 1
}
