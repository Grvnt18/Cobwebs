import Foundation

/// The watch's own settings, as the stock app's Device Settings screen
/// presents them.
///
/// Every entry's `command` is `nil` except the name tag: the target bytes for
/// these have not been discovered yet. The model is written first so that a
/// capture session has a checklist, and so the UI can be built against a
/// stable shape before the protocol is known.
///
/// Nothing here writes to the watch. Wiring a setting up means discovering its
/// command and filling in `command`.
public struct DeviceSetting: Equatable {

    public enum Section: String, CaseIterable {
        case power = "Power options"
        case personalize = "Personalize"
        case sensors = "Sensors"
        case backlight = "Backlight"
        case sound = "Sound"
        case events = "Events"
    }

    public enum Kind: Equatable {
        case toggle(default: Bool)
        /// Options as the stock app labels them. `optionsComplete` is false
        /// where only the current value has been observed.
        case choice(options: [String], default: String, optionsComplete: Bool)
        /// A time of day, such as when nightly deep sleep begins.
        case timeOfDay(defaultHour: Int, defaultMinute: Int)
        /// A duration in seconds.
        case duration(defaultSeconds: Int, optionsComplete: Bool)
        case text(maxLength: Int)
    }

    public let key: String
    public let title: String
    public let help: String
    public let section: Section
    public let kind: Kind
    /// The command target on the Nordic UART channel, once known.
    public let command: UInt8?
    public let notes: [String]

    public init(
        key: String,
        title: String,
        help: String,
        section: Section,
        kind: Kind,
        command: UInt8? = nil,
        notes: [String] = []
    ) {
        self.key = key
        self.title = title
        self.help = help
        self.section = section
        self.kind = kind
        self.command = command
        self.notes = notes
    }

    /// False while the command is undiscovered, which is all but one of them.
    public var isImplemented: Bool { command != nil }
}

public enum DeviceSettings {

    public static func inSection(_ section: DeviceSetting.Section) -> [DeviceSetting] {
        all.filter { $0.section == section }
    }

    public static func setting(key: String) -> DeviceSetting? {
        all.first { $0.key == key }
    }

    /// Settings whose command is known, so Cobwebs could actually write them.
    public static var implemented: [DeviceSetting] { all.filter(\.isImplemented) }
    public static var pending: [DeviceSetting] { all.filter { !$0.isImplemented } }

    public static let all: [DeviceSetting] = [

        // MARK: Power options

        DeviceSetting(
            key: "powerProfile", title: "Power profile",
            help: "Default is tuned for performance, with battery life up to a year.",
            section: .power,
            kind: .choice(options: ["Default"], default: "Default", optionsComplete: false),
            notes: ["Only the Default profile has been seen; the others are unknown."]
        ),
        DeviceSetting(
            key: "motion", title: "Motion",
            help: "Step counting and gesture support. Disable to save power.",
            section: .power, kind: .toggle(default: true),
            notes: ["Turning this off disables tilt and tap, which several faces rely on."]
        ),
        DeviceSetting(
            key: "autoSleep", title: "Auto sleep",
            help: "Turns the screen off on the Clock face to save power.",
            section: .power, kind: .toggle(default: false)
        ),
        DeviceSetting(
            key: "nightlyDeepSleep", title: "Nightly deep sleep",
            help: "Turns off the motion sensor and screen at a set time. Wakes on a button press only.",
            section: .power, kind: .timeOfDay(defaultHour: 0, defaultMinute: 0)
        ),
        DeviceSetting(
            key: "bluetoothAlwaysOn", title: "Bluetooth always on",
            help: "Connect without enabling the radio on the watch by hand. Slightly reduces battery life.",
            section: .power, kind: .toggle(default: false),
            notes: [
                "Governs BLE advertising only: per the vendor it does not change behaviour while connected, so it does not disable the 3-minute inactivity watchdog.",
                "It is still the critical setting, because advertising is what lets a pending reconnect find the watch after a drop.",
                "With it off, every connection needs Bluetooth switched on at the watch by hand, and background notifications are not workable.",
            ]
        ),
        DeviceSetting(
            key: "backlightTilt", title: "Backlight tilt",
            help: "Tilt to light the screen. Significantly reduces battery life. Clock face only.",
            section: .power, kind: .toggle(default: false)
        ),
        DeviceSetting(
            key: "nightModeDND", title: "Night mode DND",
            help: "From sunset to sunrise, mute beeps and hourly chimes and allow backlight tilt only after sunset. Alarm and timer audio stay on.",
            section: .power, kind: .toggle(default: false),
            notes: ["Implies the watch knows sunset and sunrise, so it has a location from somewhere."]
        ),

        // MARK: Personalize

        DeviceSetting(
            key: "nameTag", title: "Name tag",
            help: "Shown when you hold ALARM on the Clock face.",
            section: .personalize, kind: .text(maxLength: 20),
            command: 0x2F,
            notes: [
                "The one setting whose command is already known, from an independent implementation.",
                "Payload layout is still unconfirmed against this firmware.",
            ]
        ),
        DeviceSetting(
            key: "screenSaver", title: "Screen saver",
            help: "Shows the name tag on the Clock face after 30 seconds idle. Does nothing if auto sleep is on.",
            section: .personalize, kind: .toggle(default: false)
        ),
        DeviceSetting(
            key: "autoSleepPeriod", title: "Auto sleep period",
            help: "How long the watch waits before auto sleep.",
            section: .personalize, kind: .duration(defaultSeconds: 30, optionsComplete: false)
        ),
        DeviceSetting(
            key: "animations", title: "Animations",
            help: "Animate transitions between faces.",
            section: .personalize, kind: .toggle(default: true)
        ),
        DeviceSetting(
            key: "holdForHome", title: "Hold for home",
            help: "Hold MODE on any face to jump back to the Clock face.",
            section: .personalize, kind: .toggle(default: true)
        ),
        DeviceSetting(
            key: "faceTimeoutDisable", title: "Face timeout disable",
            help: "Stops the watch returning to the Clock face after three minutes without a button press.",
            section: .personalize, kind: .toggle(default: false),
            notes: ["Worth turning on while testing a face, or it walks away from you mid-test."]
        ),
        DeviceSetting(
            key: "alarmFlipSnooze", title: "Alarm flip snooze",
            help: "Flip the watch face down to snooze the alarm.",
            section: .personalize, kind: .toggle(default: false)
        ),
        DeviceSetting(
            key: "bluetoothTripleTap", title: "Bluetooth triple tap",
            help: "Triple tap on the Clock face to turn Bluetooth on.",
            section: .personalize, kind: .toggle(default: false),
            notes: ["A faster way to reach the watch than the menu, when Bluetooth always on is off."]
        ),
        DeviceSetting(
            key: "favoriteGlance", title: "Favorite glance",
            help: "Tilt twice on the Clock face to jump to a favourite face.",
            section: .personalize, kind: .toggle(default: false)
        ),
        DeviceSetting(
            key: "timeFormat", title: "Time format",
            help: "12-hour or 24-hour. Toggle lets you switch on the watch. Applies to Clock, Alarm and Sun & Moon.",
            section: .personalize,
            kind: .choice(options: ["AM/PM", "24H", "Toggle"], default: "AM/PM", optionsComplete: true)
        ),

        // MARK: Sensors

        DeviceSetting(
            key: "temperature", title: "Temperature",
            help: "Enables temperature measurements.",
            section: .sensors, kind: .toggle(default: true),
            notes: ["Ollee.temperature() presumably returns nothing useful with this off."]
        ),
        DeviceSetting(
            key: "gestures", title: "Gestures",
            help: "Motion gestures such as tilt to wake and tap.",
            section: .sensors, kind: .toggle(default: true),
            notes: ["This is why a face must never make a gesture the only way to do something."]
        ),
        DeviceSetting(
            key: "stepCountAccuracy", title: "Step count accuracy mode",
            help: "Higher accuracy for day-to-day use; disable for walks and runs.",
            section: .sensors, kind: .toggle(default: true)
        ),
        DeviceSetting(
            key: "heartRateTilt", title: "Heart rate tilt",
            help: "Wrist tilt starts a heart rate measurement.",
            section: .sensors, kind: .toggle(default: true)
        ),

        // MARK: Backlight

        DeviceSetting(
            key: "lightButton", title: "LIGHT button",
            help: "What the LIGHT button does.",
            section: .backlight,
            kind: .choice(options: ["Toggle"], default: "Toggle", optionsComplete: false)
        ),
        DeviceSetting(
            key: "backlightBrightness", title: "Backlight brightness",
            help: "How bright the backlight is.",
            section: .backlight,
            kind: .choice(options: ["Max"], default: "Max", optionsComplete: false)
        ),
        DeviceSetting(
            key: "elBluetoothSafeMode", title: "EL Bluetooth Safe Mode",
            help: "Disables the EL backlight while connected to the phone. With it off the backlight works any time but may interrupt Bluetooth.",
            section: .backlight, kind: .toggle(default: true),
            notes: [
                "Directly relevant to installing a face: the EL backlight can interrupt Bluetooth.",
                "Leave this on, and do not press LIGHT mid-install.",
            ]
        ),

        // MARK: Sound

        DeviceSetting(
            key: "audioMute", title: "Audio mute",
            help: "Mutes watch beeps and chimes. Alarm and timer audio stay on.",
            section: .sound, kind: .toggle(default: false),
            notes: ["Ollee.beep() is silent while this is on, which also silences notification alerts."]
        ),
        DeviceSetting(
            key: "stepCountChime", title: "Step count chime",
            help: "Chime when the daily step goal is reached.",
            section: .sound, kind: .toggle(default: true)
        ),
        DeviceSetting(
            key: "bluetoothChime", title: "Bluetooth chime",
            help: "Chime when Bluetooth is activated.",
            section: .sound, kind: .toggle(default: true)
        ),

        // MARK: Events

        DeviceSetting(
            key: "eventsCounter", title: "Events - Counter enable",
            help: "Store counter events.",
            section: .events, kind: .toggle(default: true)
        ),
        DeviceSetting(
            key: "eventsStopwatch", title: "Events - Stopwatch enable",
            help: "Store stopwatch events.",
            section: .events, kind: .toggle(default: true),
            notes: ["The Events list may continue past what has been seen."]
        ),
    ]
}
