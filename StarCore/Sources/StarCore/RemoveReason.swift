import Foundation

// why we are or are not removing a group
// Proto mirror: Star_V1_RemoveReason in daemon/proto/star.proto — keep cases in sync.
public enum RemoveReason: Equatable,
                          Codable,
                          Sendable,
                          Hashable
{
   case userSelected(Bool)      // true if should remove
   case fromClassifier(Double)      // 1 if should remove, -1 if not

   public var name: String {
        get {
            switch self {
            case .userSelected(let willRemove): return "user selected \(willRemove)"
            case .fromClassifier(let willRemove): return "decision tree \(willRemove)"
            }
        }
   }

   public var willRemove: Bool {
        get {
            switch self {
            case .userSelected(let willRemove):
                return willRemove
            case .fromClassifier(let willRemove):
                return willRemove > 0
            }
        }
   }

   // Two classifier decisions are the same when they agree on `willRemove`: the score is
   // deliberately ignored.  A user decision never equals a classifier one.
   public static func == (lhs: RemoveReason, rhs: RemoveReason) -> Bool {
      switch (lhs, rhs) {
      case (.userSelected, .userSelected), (.fromClassifier, .fromClassifier):
          lhs.willRemove == rhs.willRemove
      default:
          false
      }
   }

   // must agree with ==, so the synthesized hash (which includes the raw score) won't do
   public func hash(into hasher: inout Hasher) {
      switch self {
      case .userSelected: hasher.combine(0)
      case .fromClassifier: hasher.combine(1)
      }
      hasher.combine(willRemove)
   }
}
