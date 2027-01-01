/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

import Foundation

/*

 Verbose Log functions:

   Log.verbose()
   Log.verbose("something happened")
   Log.verbose("something happened", somedata)
   Log.verbose(somedata)
   Log.verbose("something happened", [somedata, otherdata])
   Log.verbose([somedata, otherdata])

   or 

   Log.v()
   Log.v("something happened")
   Log.v("something happened", somedata)
   Log.v(somedata)
   Log.v("something happened", [somedata, otherdata])
   Log.v([somedata, otherdata])

 Debug Log functions:

   Log.debug()
   Log.debug("something happened")
   Log.debug("something happened", somedata)
   Log.debug(somedata)
   Log.debug("something happened", [somedata, otherdata])
   Log.debug([somedata, otherdata])

   or 

   Log.d()
   Log.d("something happened")
   Log.d("something happened", somedata)
   Log.d(somedata)
   Log.d("something happened", [somedata, otherdata])
   Log.d([somedata, otherdata])

 Info Log functions:

   Log.info()
   Log.info("something happened")
   Log.info("something happened", somedata)
   Log.info(somedata)
   Log.info("something happened", [somedata, otherdata])
   Log.info([somedata, otherdata])

   or 

   Log.i()
   Log.i("something happened")
   Log.i("something happened", somedata)
   Log.i(somedata)
   Log.i("something happened", [somedata, otherdata])
   Log.i([somedata, otherdata])

 Warn Log functions:

   Log.warn()
   Log.warn("something happened")
   Log.warn("something happened", somedata)
   Log.warn(somedata)
   Log.warn("something happened", [somedata, otherdata])
   Log.warn([somedata, otherdata])

   or 

   Log.w()
   Log.w("something happened")
   Log.w("something happened", somedata)
   Log.w(somedata)
   Log.w("something happened", [somedata, otherdata])
   Log.w([somedata, otherdata])

 Error Log functions:

   Log.error()
   Log.error("something happened")
   Log.error("something happened", somedata)
   Log.error(somedata)
   Log.error("something happened", [somedata, otherdata])
   Log.error([somedata, otherdata])
   Log.error(error) // can be any Error

   or 

   Log.e()
   Log.e("something happened")
   Log.e("something happened", somedata)
   Log.e(somedata)
   Log.e("something happened", [somedata, otherdata])
   Log.e([somedata, otherdata])
   Log.e(error) // can be any Error


 When called with no arguments, the above functions will simply record that an event
 of some type (debug, info, warn, error) occured at a specific time, in a particular file,
 function, and line number.

 While not required, arguments can be given in the format of a string, and/or some data.  

 In all cases, 'some data' is handled generically.

 If somedata is Encodable, handlers will be passed a LogData as such.
 Encodable log data will represent this data as json via the string description property.
 If somedata is CustomStringConvertible the description property will be used.
 Otherwise a string describing it will be used by handlers.

*/

public class Log {

    /*
        Handlers can be set during app startup in the app delegate as follows:

        Log.add(handler: ConsoleLogHandler(at: .info), for: .console)
        Log.add(handler: FileLogHandler(at: .debug), for: .file)

     Adding and removing a handler are queued with the lines, so they take effect in call
     order: a handler sees every line logged after it is added, up to its removal, and none
     logged outside that. Behind a backlog, both wait for the lines already queued.
     */
    public static func add(handler: LogHandler, for outputType: Log.Output) {
        if handler.level > minimumLogLevel {
            minimumLogLevel = handler.level
        }
        gremlin.enqueueAdd(handler: handler, for: outputType)
    }

    public static func removeHandler(for outputType: Log.Output) {
        gremlin.enqueueRemove(for: outputType)
    }

    private nonisolated(unsafe) static var minimumLogLevel: Log.Level = .error

    /// Whether a line at `level` would be recorded at all. Check this before computing a log
    /// message that is expensive or needs an `await` to build; `Log.i("\(...)")` itself only
    /// evaluates its message after this test, so it is the work *around* a call that this guards.
    public static func isEnabled(_ level: Level) -> Bool { level <= minimumLogLevel }
    
    public enum Output: Sendable {
        case console
        case file
        case alert
        case gui

        /// The always-on log that exists so a crash leaves evidence.
        ///
        /// Distinct from `.file`, which is the user-facing opt-in log: handlers are keyed by
        /// output type, so sharing one slot would mean a user turning their own file log on
        /// or off silently replaced or removed the diagnostic one. See
        /// `StarCore.DiagnosticLog`.
        case diagnostic
    }

    public nonisolated(unsafe) static var name: String = "log"
    public nonisolated(unsafe) static var nameSuffix: String?

    public static let dispatchGroup = DispatchGroup()
    
    public enum Level: String,
                       Sendable,
                       CustomStringConvertible,
                       CaseIterable,
                       Decodable
    {
        case verbose
        case debug
        case info
        case warn
        case error
        
        public static func <=(_ left: Level, right: Level) -> Bool {
            return left.num <= right.num
        }

        public static func <(_ left: Level, right: Level) -> Bool {
            return left.num < right.num
        }

        public static func >=(_ left: Level, right: Level) -> Bool {
            return left.num >= right.num
        }

        public static func >(_ left: Level, right: Level) -> Bool {
            return left.num > right.num
        }

        public static func ==(_ left: Level, right: Level) -> Bool {
            return left.num == right.num
        }

        public var emo: String {
            switch self {
            case .verbose:
                return "💦"
            case .debug:
                return "👩‍💻"
            case .info:
                return "🚩"
            case .warn:
                return "⚠️"
            case .error:
                return "☠️"
            }
        }

        public var description: String {
            switch self {
            case .verbose:
                return "VERBOSE"
            case .debug:
                return "DEBUG"
            case .info:
                return "INFO"
            case .warn:
                return "WARN"
            case .error:
                return "ERROR"
            }
        }

        private var num: Int {
            switch self {
            case .verbose:
                return 4
            case .debug:
                return 3
            case .info:
                return 2
            case .warn:
                return 1
            case .error:
                return 0
            }
        }
    }
}

extension Log {                 
    /*
       Log.verbose()
       Log.verbose("something happened")
     */
    public static func verbose(_ message: @autoclosure () -> String? = nil,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line)
    {
        logInternal(message, at: Level.verbose, file, function, line)
    }

    /*
       Log.verbose("something happened", somedata)
     */
    public static func verbose<T>(_ message: @autoclosure () -> String? = nil,
                                  _ data: T?,
                                  file: String = #file,
                                  function: String = #function,
                                  line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .verbose, file, function, line)
    }
    
    /*
       Log.verbose(somedata)
     */
    public static func verbose<T>(_ data: T?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .verbose, file, function, line)
    }
    
    /*
       Log.verbose("something happened", [somedata, otherdata])
     */
    public static func verbose<T>(_ message: @autoclosure () -> String? = nil,
                                _ data: [T]?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .verbose, file, function, line)
    }
    
    /*
       Log.verbose([somedata, otherdata])
     */
    public static func verbose<T>(_ data: [T]?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .verbose, file, function, line)
    }
}

extension Log {                 
    /*
       Log.v()
       Log.v("something happened")
     */
    public static func v(_ message: @autoclosure () -> String? = nil,
                         file: String = #file,
                         function: String = #function,
                         line: Int = #line)
    {
        logInternal(message, at: Level.verbose, file, function, line)
    }

    /*
     Log.v("something happened", somedata)
     */
    public static func v<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line)  where T: Sendable
    {
        logInternal(message, with: data, at: .verbose, file, function, line)
    }
    
    /*
       Log.v(somedata)
     */
    public static func v<T>(_ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .verbose, file, function, line)
    }
    
    /*
       Log.v("something happened", [somedata, otherdata])
     */
    public static func v<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .verbose, file, function, line)
    }
    
    /*
       Log.v([somedata, otherdata])
     */
    public static func v<T>(_ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .verbose, file, function, line)
    }
}


extension Log {                 
    /*
       Log.debug()
       Log.debug("something happened")
     */
    public static func debug(_ message: @autoclosure () -> String? = nil,
                             file: String = #file,
                             function: String = #function,
                             line: Int = #line)
    {
        logInternal(message, at: Level.debug, file, function, line)
    }

    /*
       Log.debug("something happened", somedata)
     */
    public static func debug<T>(_ message: @autoclosure () -> String? = nil,
                                _ data: T?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .debug, file, function, line)
    }
    
    /*
       Log.debug(somedata)
     */
    public static func debug<T>(_ data: T?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .debug, file, function, line)
    }
    
    /*
       Log.debug("something happened", [somedata, otherdata])
     */
    public static func debug<T>(_ message: @autoclosure () -> String? = nil,
                                _ data: [T]?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .debug, file, function, line)
    }
    
    /*
       Log.debug([somedata, otherdata])
     */
    public static func debug<T>(_ data: [T]?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .debug, file, function, line)
    }
}

extension Log {                 
    /*
       Log.d()
       Log.d("something happened")
     */
    public static func d(_ message: @autoclosure () -> String? = nil,
                         file: String = #file,
                         function: String = #function,
                         line: Int = #line)
    {
        logInternal(message, at: Level.debug, file, function, line)
    }

    /*
     Log.d("something happened", somedata)
     */
    public static func d<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .debug, file, function, line)
    }
    
    /*
       Log.d(somedata)
     */
    public static func d<T>(_ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .debug, file, function, line)
    }
    
    /*
       Log.d("something happened", [somedata, otherdata])
     */
    public static func d<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .debug, file, function, line)
    }
    
    /*
       Log.d([somedata, otherdata])
     */
    public static func d<T>(_ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .debug, file, function, line)
    }
}

extension Log {                 // info
    /*
       Log.info()
       Log.info("something happened")
     */
    public static func info(_ message: @autoclosure () -> String? = nil,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line)
    {
        logInternal(message, at: .info, file, function, line)
    }

    /*
       Log.info("something happened", somedata)
     */
    public static func info<T>(_ message: @autoclosure () -> String? = nil,
                               _ data: T?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .info, file, function, line)
    }

    /*
       Log.info(somedata)
     */
    public static func info<T>(_ data: T?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .info, file, function, line)
    }

    /*
       Log.info("something happened", [somedata, otherdata])
     */
    public static func info<T>(_ message: @autoclosure () -> String? = nil,
                               _ data: [T]?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .info, file, function, line)
    }

    /*
       Log.info([somedata, otherdata])
     */
    public static func info<T>(_ data: [T]?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .info, file, function, line)
    }
}

extension Log {                 // i
    /*
       Log.i()
       Log.i("something happened")
     */
    public static func i(_ message: @autoclosure () -> String? = nil,
                         file: String = #file,
                         function: String = #function,
                         line: Int = #line)
    {
        logInternal(message, at: .info, file, function, line)
    }

    /*
       Log.i("something happened", somedata)
     */
    public static func i<T>(_ message: @autoclosure () -> String? = nil,
                               _ data: T?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .info, file, function, line)
    }

    /*
       Log.i(somedata)
     */
    public static func i<T>(_ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .info, file, function, line)
    }

    /*
       Log.i("something happened", [somedata, otherdata])
     */
    public static func i<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .info, file, function, line)
    }

    /*
       Log.i([somedata, otherdata])
     */
    public static func i<T>(_ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .info, file, function, line)
    }
}

extension Log {
    /*
       Log.warn()
       Log.warn("something happened")
     */
    public static func warn(_ message: @autoclosure () -> String? = nil,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line)
    {
        logInternal(message, at: .warn, file, function, line)
    }

    /*
       Log.warn("something happened", somedata)
     */
    public static func warn<T>(_ message: @autoclosure () -> String? = nil,
                               _ data: T?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .warn, file, function, line)
    }

    /*
       Log.warn(somedata)
     */
    public static func warn<T>(_ data: T?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .warn, file, function, line)
    }

    /*
       Log.warn("something happened", [somedata, otherdata])
     */
    public static func warn<T>(_ message: @autoclosure () -> String? = nil,
                               _ data: [T]?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .warn, file, function, line)
    }

    /*
       Log.warn([somedata, otherdata])
     */
    public static func warn<T>(_ data: [T]?,
                               file: String = #file,
                               function: String = #function,
                               line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .warn, file, function, line)
    }
}

extension Log {
    /*
       Log.w()
       Log.w("something happened")
     */
    public static func w(_ message: @autoclosure () -> String? = nil,
                         file: String = #file,
                         function: String = #function,
                         line: Int = #line)
    {
        logInternal(message, at: .warn, file, function, line)
    }

    /*
       Log.w("something happened", somedata)
     */
    public static func w<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .warn, file, function, line)
    }

    /*
       Log.w(somedata)
     */
    public static func w<T>(_ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .warn, file, function, line)
    }

    /*
       Log.w("something happened", [somedata, otherdata])
     */
    public static func w<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .warn, file, function, line)
    }

    /*
       Log.w([somedata, otherdata])
     */
    public static func w<T>(_ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .warn, file, function, line)
    }
}

extension Log {
    /*
       Log.error()
       Log.error("something happened")
     */
    public static func error(_ message: @autoclosure () -> String? = nil,
                             file: String = #file,
                             function: String = #function,
                             line: Int = #line)
    {
        logInternal(message,
                    at: .error,
                    file, function, line)
    }

    /*
       Log.error(error)
     */
    public static func error(_ error: Error? = nil,
                             file: String = #file,
                             function: String = #function,
                             line: Int = #line)
    {
        logInternal({ error.map { "\($0)" } }, at: .error, file, function, line)
    }

    /*
       Log.error(somedata)
       Log.error("something happened", somedata)
     */
    public static func error<T>(_ message: @autoclosure () -> String? = nil,
                                _ data: T?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .error, file, function, line)
    }

    /*
       Log.error("something happened", [somedata, otherdata])
     */
    public static func error<T>(_ data: T?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .error, file, function, line)
    }

    /*
       Log.error([somedata, otherdata])
     */
    public static func error<T>(_ message: @autoclosure () -> String? = nil,
                                _ data: [T]?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .error, file, function, line)
    }

    /*
       Log.error([somedata, otherdata])
     */
    public static func error<T>(_ data: [T]?,
                                file: String = #file,
                                function: String = #function,
                                line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .error, file, function, line)
    }

}

extension Log {
    /*
       Log.e()
       Log.e("something happened")
     */
    public static func e(_ message: @autoclosure () -> String? = nil,
                         file: String = #file,
                         function: String = #function,
                         line: Int = #line)
    {
        logInternal(message,
                    at: .error,
                    file, function, line)
    }

    /*
       Log.error(error)
     */
    public static func e(_ error: Error? = nil,
                         file: String = #file,
                         function: String = #function,
                         line: Int = #line)
    {
        logInternal({ error.map { "\($0)" } }, at: .error, file, function, line)
    }

    /*
       Log.e(somedata)
       Log.e("something happened", somedata)
     */
    public static func e<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .error, file, function, line)
    }

    /*
       Log.e("something happened", [somedata, otherdata])
     */
    public static func e<T>(_ data: T?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .error, file, function, line)
    }

    /*
       Log.e([somedata, otherdata])
     */
    public static func e<T>(_ message: @autoclosure () -> String? = nil,
                            _ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(message, with: data, at: .error, file, function, line)
    }

    /*
       Log.e([somedata, otherdata])
     */
    public static func e<T>(_ data: [T]?,
                            file: String = #file,
                            function: String = #function,
                            line: Int = #line) where T: Sendable
    {
        logInternal(with: data, at: .error, file, function, line)
    }
}

// after here are the internal implemenation details

fileprivate extension Log {
    static func logInternal(_ message: () -> String? = { nil },
                            at logLevel: Level,
                            _ file: String,
                            _ function: String,
                            _ line: Int)
    {
        logInternal(message, with: Optional<Int>.none, at: logLevel, file, function, line)
    }

    /// Synchronous: the level test, the message evaluation and the queue append all happen on
    /// the calling thread, in call order. This used to spawn a `Task` per line that hopped
    /// through three actors before the line reached the queue, which cost far more than the
    /// line and let lines from one thread overtake each other. A line below the minimum level
    /// now costs one comparison, and its message is never built.
    static func logInternal<T>(_ message: () -> String? = { nil },
                               with data: T? = Optional<T>.none,
                               at logLevel: Level,
                               _ file: String,
                               _ function: String,
                               _ line: Int) where T: Sendable
    {
        if logLevel > minimumLogLevel { return }

        // the base every handler reads it back with
        let logTime = Date().timeIntervalSinceReferenceDate

        var string = ""

        if let text = message() {
            string = text
        } else if data != nil {
            string = logLevel.description
        }

        var extraData: LogData?

        if let data = data {
            if let stringConvertibleData = data as? CustomStringConvertible {
                // the description of any CustomStringConvertible data
                extraData = StringLogData(with: stringConvertibleData)
            } else {
                // our final fallback for data we don't have a better way to encode
                extraData = StringLogData(with: data)
            }
        }

        gremlin.enqueue(string, at: logLevel,
                        logTime: logTime, extraData: extraData,
                        file, function, line)
    }
}

public struct LogHolder: Sendable {
    let message: String
    let fileLocation: String
    let data: LogData?
    let logLevel: Log.Level
    let logTime: TimeInterval
}

public let gremlin = LogGremlin()

/// The lines not yet handed to the handlers, behind a lock so that producers on any thread can
/// append without going through the gremlin actor.
///
/// Handler changes are queued here too, between the lines, so that a line logged right after
/// `Log.add` cannot reach the handlers before the handler does.
///
/// Read from a moving head rather than with `removeFirst()`, which shifts every element
/// behind it and so made each line cost the length of the backlog.  That is quadratic in
/// exactly the case it matters: with millions of lines queued, every line drained moved
/// hundreds of megabytes, so draining got slower the further behind it fell.  The consumed
/// prefix is dropped in one go once it is at least half the array, which keeps both the
/// per-line cost and the dead storage bounded.
///
/// The drain parks on `waitForWork()` and an append wakes it, instead of polling every
/// millisecond: an idle process no longer wakes a thousand times a second, and a line is
/// handed on as soon as it arrives.
final class LogQueue: @unchecked Sendable {
    enum Entry {
        case line(LogHolder)
        case add(LogHandler, Log.Output)
        case remove(Log.Output)
    }

    private let lock = NSLock()
    private var pending: [Entry] = []
    private var head = 0
    private var minimumLevel: Log.Level = .error
    private var parked: CheckedContinuation<Void, Never>?

    func setMinimumLevel(_ level: Log.Level) {
        lock.lock(); defer { lock.unlock() }
        if level < minimumLevel { minimumLevel = level }
    }

    func append(_ holder: LogHolder) {
        lock.lock()
        guard holder.logLevel >= minimumLevel else { lock.unlock(); return }
        appendAndUnlock(.line(holder))
    }

    /// Queue a handler change. No level applies to it.
    func appendControl(_ entry: Entry) {
        lock.lock()
        appendAndUnlock(entry)
    }

    /// Called with the lock held; releases it, then wakes a parked drain.
    private func appendAndUnlock(_ entry: Entry) {
        pending.append(entry)
        let waiter = parked
        parked = nil
        lock.unlock()
        waiter?.resume()
    }

    /// Everything not yet taken: lines and handler changes alike.
    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count - head
    }

    func next() -> Entry? {
        lock.lock(); defer { lock.unlock() }
        guard head < pending.count else { return nil }
        let entry = pending[head]
        head += 1
        if head == pending.count {
            // Drained.  Keep the storage only if it is small; a backlog's worth of capacity
            // held for the rest of the session would be the backlog's memory all over again.
            pending.removeAll(keepingCapacity: pending.count <= 4096)
            head = 0
        } else if head >= 1024, head * 2 >= pending.count {
            pending.removeFirst(head)
            head = 0
        }
        return entry
    }

    /// Returns when there is something queued, or when `wake()` is called. Checks and parks
    /// under one lock, so an append cannot slip between the two and be missed.
    func waitForWork() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if head < pending.count {
                lock.unlock()
                continuation.resume()
            } else {
                if let existing = parked { existing.resume() }  // never strand a second waiter
                parked = continuation
                lock.unlock()
            }
        }
    }

    func wake() {
        lock.lock()
        let waiter = parked
        parked = nil
        lock.unlock()
        waiter?.resume()
    }
}

// this little guy just sits around and keeps the logs orderly by handling one log line at at time
public actor LogGremlin {

    private var running = true

    private func isRunning() -> Bool { running }

    /// Appended to by any thread, drained by this actor.
    nonisolated let queue = LogQueue()

    /// Flush everything still queued to the handlers and stop the background drain.  Queued
    /// handler changes are applied on the way.
    public func finishLogging() async {
        running = false
        queue.wake()
        // Lines are appended synchronously now, so there is no in-flight work to wait for:
        // whatever has been logged is in the queue.
        repeat { logBatch(limit: 1 << 20) } while pendingLogCount() > 0
    }

    // `self`, not the global `gremlin`.  This used to reach for the global on both lines, which
    // made every instance other than the singleton parasitic: its drain loop pulled lines off
    // the global queue and handed them to the global's handlers, while `finishLogging` below
    // checked `self.pendingLogCount()` — so a non-global gremlin holding queued lines would spin
    // there forever.  Identical behaviour for the singleton, since there self *is* the global.
    // internal rather than fileprivate so the tests can drive one drain step directly; going
    // through finishLogging() instead would cost its 100ms poll on every case.
    func logNext() async {
        if let log = nextLog() { dispatch(log) }
    }

    /// Hand up to `limit` queued lines to the handlers, oldest first.
    ///
    /// What the drain loop calls instead of `logNext()`, so that a backlog is worked off
    /// in batches rather than one line at a time.  Bounded rather than "everything queued",
    /// so a long backlog does not hold the actor shut against the producers behind it.
    func logBatch(limit: Int = 1024) {
        var handled = 0
        while handled < limit, let log = nextLog() {
            dispatch(log)
            handled += 1
        }
    }

    private func dispatch(_ log: LogHolder) {
        for handler in handlers.values where log.logLevel <= handler.level {
            handler.log(message: log.message,
                        at: log.fileLocation,
                        with: log.data,
                        at: log.logLevel,
                        logTime: log.logTime)
        }
    }

    /// - Parameter selfDraining: whether to start the background loop that hands queued lines to
    ///   the handlers.  Always true in production — the global `gremlin` below relies on it.
    ///   Passing false gives a gremlin that only moves when `logNext()` is called explicitly,
    ///   which is the only way to inspect the queue without racing the loop that empties it.
    public init(selfDraining: Bool = true) {
        guard selfDraining else { return }
        Task {
            while await self.isRunning() {
                await self.logBatch()
                await self.queue.waitForWork()
            }
        }
    }

    private var handlers: [Log.Output : LogHandler] = [:]

    public func getHandlers() -> [Log.Output : LogHandler] { handlers }

    func removeHandler(for outputType: Log.Output) {
        handlers.removeValue(forKey: outputType)
        // XXX recompute minimumLogLevel here?
    }

    func add(handler: LogHandler, for outputType: Log.Output) {
        handlers[outputType] = handler
        queue.setMinimumLevel(handler.level)
    }

    /// The number of queued entries, handler changes included.
    public func pendingLogCount() -> Int { queue.count }

    /// The next queued line, after applying any handler changes queued ahead of it.  Returns
    /// nil once the queue is empty, by which point trailing changes have been applied too.
    func nextLog() -> LogHolder? {
        while let entry = queue.next() {
            switch entry {
            case .line(let log):
                return log
            case .add(let handler, let outputType):
                add(handler: handler, for: outputType)
            case .remove(let outputType):
                removeHandler(for: outputType)
            }
        }
        return nil
    }

    /// Queue a handler to be installed once the lines logged so far have been handed on.
    nonisolated func enqueueAdd(handler: LogHandler, for outputType: Log.Output) {
        queue.appendControl(.add(handler, outputType))
    }

    /// Queue a handler's removal; it still gets the lines logged before this call.
    nonisolated func enqueueRemove(for outputType: Log.Output) {
        queue.appendControl(.remove(outputType))
    }

    /// Queue a line from any thread, without going through the actor. This is what `Log.*`
    /// calls; the actor-isolated `log` below is the same append, kept for callers that are
    /// already on the actor.
    nonisolated func enqueue(_ message: String,
                             at logLevel: Log.Level,
                             logTime: TimeInterval,
                             extraData: LogData? = nil,
                             _ file: String,
                             _ function: String,
                             _ line: Int)
    {
        let filename = file.components(separatedBy: "/").last ?? file
        let fileLocation = "\(filename)@\(line)"
        queue.append(LogHolder(message: message,
                               fileLocation: fileLocation,
                               data: extraData,
                               logLevel: logLevel,
                               logTime: logTime))
    }

    func log(_ message: String,
             at logLevel: Log.Level,
             logTime: TimeInterval,
             extraData: LogData? = nil,
             _ file: String,
             _ function: String,
             _ line: Int)
    {
        enqueue(message, at: logLevel, logTime: logTime, extraData: extraData, file, function, line)
    }
}


// after here is all testing code

#if DEBUG
// this is helpful when testing logging, to see a few test lines, and then avoid further spew 
public func LOG_ABORT() {
    Log.dispatchGroup.enter()
    Task {
        await TaskWaiter.shared.task {
            print("\n\n")
            print("☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️")
            print("☠️☠️☠️ was asked to abort ☠️☠️☠️")
            print("☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️☠️")
            print("\n\n")
            Log.dispatchGroup.leave()
            abort()
        }
    }
}

#else
public func LOG_ABORT() {}
#endif
