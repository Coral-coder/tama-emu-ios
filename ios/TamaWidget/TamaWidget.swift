// The Home Screen widget: the Tama played last in the app, as the app last saw it. The app writes
// what it saw into the keychain group the two share (WidgetStore in ios/Runner/AppDelegate.swift).
import Security
import SwiftUI
import UIKit
import WidgetKit

struct Pet {
  var name: String
  var hunger: Int // 0...6
  var happy: Int // 0...20
  var sick: Int
  var sitter: Bool
  var at: Date
  var picture: UIImage?

  static func read() -> Pet? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "TamaKeychainGroup") as? String else { return nil }
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "tama.widget",
      kSecAttrAccount as String: "pet",
      kSecAttrAccessGroup as String: group,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var out: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
          let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let d = plist as? [String: Any] else { return nil }
    return Pet(name: d["name"] as? String ?? "Tama",
               hunger: d["hunger"] as? Int ?? 0,
               happy: d["happy"] as? Int ?? 0,
               sick: d["sick"] as? Int ?? 0,
               sitter: d["sitter"] as? Bool ?? false,
               at: d["at"] as? Date ?? Date(),
               picture: (d["picture"] as? Data).flatMap { UIImage(data: $0) })
  }

  var status: String {
    if sick >= 4 { return "Died" }
    if sitter { return "With the sitter" }
    if sick != 0 { return "Sick" }
    if hunger <= 1 { return "Hungry" }
    if happy <= 3 { return "Wants to play" }
    return "Doing fine"
  }
}

struct PetEntry: TimelineEntry {
  let date: Date
  let pet: Pet?
}

struct PetProvider: TimelineProvider {
  func placeholder(in context: Context) -> PetEntry { PetEntry(date: Date(), pet: nil) }

  func getSnapshot(in context: Context, completion: @escaping (PetEntry) -> Void) {
    completion(PetEntry(date: Date(), pet: Pet.read()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<PetEntry>) -> Void) {
    let entry = PetEntry(date: Date(), pet: Pet.read())
    completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
  }
}

struct PetBar: View {
  let icon: String
  let value: Double
  let color: Color

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: icon).font(.system(size: 9)).foregroundColor(color).frame(width: 12)
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(color.opacity(0.25))
          Capsule().fill(color).frame(width: g.size.width * CGFloat(min(max(value, 0), 1)))
        }
      }
      .frame(height: 6)
    }
  }
}

struct PetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: PetEntry

  var body: some View {
    if #available(iOS 17.0, *) {
      content.containerBackground(for: .widget) { Color.black }
    } else {
      ZStack {
        Color.black
        content.padding(12)
      }
    }
  }

  private var content: some View {
    Group {
      if let pet = entry.pet {
        if family == .systemMedium {
          HStack(spacing: 12) {
            picture(pet)
            VStack(alignment: .leading, spacing: 6) {
              Text(pet.name).font(.headline).lineLimit(1)
              Text(pet.status).font(.subheadline).lineLimit(1)
              bars(pet)
              seen(pet)
            }
          }
        } else {
          VStack(spacing: 4) {
            picture(pet)
            bars(pet)
            HStack(spacing: 4) {
              Text(pet.status).lineLimit(1)
              Spacer(minLength: 2)
              Text(pet.at, style: .time)
            }
            .font(.caption2)
          }
        }
      } else {
        Text("Open Tama to see your Tamagotchi here.").font(.footnote).multilineTextAlignment(.center)
      }
    }
    .foregroundColor(.white)
  }

  @ViewBuilder private func picture(_ pet: Pet) -> some View {
    if let image = pet.picture {
      Image(uiImage: image).resizable().interpolation(.none).aspectRatio(contentMode: .fit).cornerRadius(8)
    } else {
      Image(systemName: "moon.zzz.fill").font(.largeTitle).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func bars(_ pet: Pet) -> some View {
    VStack(spacing: 3) {
      PetBar(icon: "fork.knife", value: Double(pet.hunger) / 6, color: .orange)
      PetBar(icon: "heart.fill", value: Double(pet.happy) / 20, color: .pink)
    }
  }

  private func seen(_ pet: Pet) -> some View {
    (Text("Seen ") + Text(pet.at, style: .relative) + Text(" ago")).font(.caption2).opacity(0.7).lineLimit(1)
  }
}

@main
struct TamaWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "TamaPet", provider: PetProvider()) { entry in
      PetView(entry: entry)
    }
    .configurationDisplayName("Tama")
    .description("Your Tamagotchi's latest picture, hunger and happiness.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
