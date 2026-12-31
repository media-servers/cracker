import UIKit
import Flutter
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self

    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) {
      granted, error in
      if granted {
        print("Notification permission granted for debug handler")
      } else if let error = error {
        print("Error requesting notification permission: \(error)")
      }
    }

    WorkmanagerDebug.setCurrent(NotificationDebugHandler())

    WorkmanagerPlugin.registerBGProcessingTask(
      withIdentifier: "nl.jknaapen.fladder.update_notifications_check_debug")
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: "nl.jknaapen.fladder.update_notifications_check",
      frequency: NSNumber(value: 20 * 60))

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private var castChannel: FlutterMethodChannel?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    let channel = FlutterMethodChannel(name: "com.cheesy.cracker/cast_discovery", binaryMessenger: messenger)
    self.castChannel = channel

    CastRelayServer.shared.onSyncAction = { [weak self] rawJson in
      self?.castChannel?.invokeMethod("onSyncAction", arguments: rawJson)
    }

    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "startGo2TvServer":
        let upstreamUrl = (args?["upstreamUrl"] as? String) ?? ""
        let title = args?["title"] as? String
        let subUrl = args?["subtitleUpstreamUrl"] as? String
        let mdnsHostname = args?["mdnsHostname"] as? String
        let customLogoPath = args?["customLogoPath"] as? String
        let totalDurationSec = (args?["totalDurationSec"] as? NSNumber)?.doubleValue ?? 0
        CastRelayServer.shared.startOrUpdate(
          upstreamUrl: upstreamUrl,
          title: title,
          subtitleUpstreamUrl: subUrl,
          preferredHostname: mdnsHostname,
          customLogoPath: customLogoPath,
          totalDurationSec: totalDurationSec
        ) { res in
          DispatchQueue.main.async {
            switch res {
            case .success(let info):
              result(info)
            case .failure(let err):
              result(FlutterError(code: "SERVER_ERROR", message: err.localizedDescription, details: nil))
            }
          }
        }

      case "setLauncherIconPreset":
        let preset = (args?["preset"] as? String) ?? "classic"
        let iconName: String? = switch preset {
        case "amoled": "CrackerAmoled"
        case "sunset": "CrackerSunset"
        case "monochrome": "CrackerMono"
        default: nil
        }
        DispatchQueue.main.async {
          if UIApplication.shared.supportsAlternateIcons {
            UIApplication.shared.setAlternateIconName(iconName) { err in
              if let err = err {
                result(FlutterError(code: "ICON_PRESET_ERROR", message: err.localizedDescription, details: nil))
              } else {
                result(true)
              }
            }
          } else {
            result(false)
          }
        }

      case "stopGo2TvServer":
        CastRelayServer.shared.stop()
        result(true)

      case "setStreamUrl":
        let upstreamUrl = (args?["upstreamUrl"] as? String) ?? ""
        let title = args?["title"] as? String
        let subUrl = args?["subtitleUpstreamUrl"] as? String
        CastRelayServer.shared.setStreamUrl(upstreamUrl: upstreamUrl, title: title, subtitleUpstreamUrl: subUrl)
        result(true)

      case "setRelayTracks":
        let audioIdx = (args?["audioIndex"] as? NSNumber)?.intValue
        let subIdx = (args?["subtitleIndex"] as? NSNumber)?.intValue
        let subUrl = args?["subtitleUrl"] as? String
        let upstreamUrl = args?["upstreamUrl"] as? String
        CastRelayServer.shared.setRelayTracks(
          audioIndex: audioIdx,
          subtitleIndex: subIdx,
          subtitleUrl: subUrl,
          upstreamUrl: upstreamUrl
        )
        result(true)

      case "updateSyncState":
        let playing = (args?["playing"] as? Bool) ?? false
        let posSec = (args?["positionSec"] as? NSNumber)?.doubleValue ?? 0.0
        CastRelayServer.shared.updateSyncState(playing: playing, positionSec: posSec)
        result(true)

      case "scanNsdOnWifi":
        let timeoutMs = (args?["timeoutMs"] as? NSNumber)?.intValue ?? 4500
        let serviceType = (args?["serviceType"] as? String) ?? "_googlecast._tcp."
        CastRelayServer.shared.scanBonjour(serviceType: serviceType, timeoutMs: timeoutMs) { devices in
          DispatchQueue.main.async { result(devices) }
        }

      case "scanSsdpOnWifi":
        result([])

      case "getNetworkInfo":
        result(CastRelayServer.shared.getNetworkInfo())

      case "hasExternalDisplay":
        result(ExternalDisplaySceneDelegate.isExternalDisplayConnected)

      case "sendBrowserCommand":
        let cmd = (args?["cmd"] as? String) ?? ""
        let value = (args?["value"] as? NSNumber)?.doubleValue
        if cmd == "play" {
          CastRelayServer.shared.updateSyncState(playing: true, positionSec: value ?? 0)
        } else if cmd == "pause" || cmd == "stop" {
          CastRelayServer.shared.updateSyncState(playing: false, positionSec: value ?? 0)
        } else if cmd == "seek", let v = value {
          CastRelayServer.shared.updateSyncState(playing: true, positionSec: v)
        }
        result(true)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // Shows a notification for background tasks when the app is in the foreground
  // override func userNotificationCenter(
  //   _ center: UNUserNotificationCenter,
  //   willPresent notification: UNNotification,
  //   withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  // ) {
  //   completionHandler(.alert) 
  // }
}
