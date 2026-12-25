import CoreLocation
import DesignSystem
import Domain
import MapKit
import SwiftUI
import UIKit

struct ShareLocationSheet: View {
  let viewModel: RoomViewModel

  @State private var model = LocationShareModel(locator: SystemLocator())
  @State private var camera = MapCameraPosition.automatic
  @State private var center: CLLocationCoordinate2D?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      map
        .safeAreaInset(edge: .bottom) { controls }
        .navigationTitle(localized("Location"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(localized("Cancel")) { dismiss() }
          }
          ToolbarItem(placement: .primaryAction) {
            Button(localized("Show my position"), systemImage: "location") {
              model.locate()
              centerOnFix()
            }
            .disabled(model.access == .denied)
          }
        }
    }
    .onAppear { model.start() }
    .onDisappear { model.stop() }
    .onChange(of: model.fix) {
      if model.pin == nil { centerOnFix() }
    }
  }

  private var map: some View {
    MapReader { proxy in
      Map(position: $camera) {
        if let fix = model.fix {
          Marker(
            localized("My position"), systemImage: "location.fill",
            coordinate: coordinate(fix.point)
          )
          .tint(.blue)
        }
        if let pin = model.pin {
          Marker(localized("Pin"), coordinate: coordinate(pin))
        }
      }
      .onMapCameraChange { center = $0.region.center }
      .onTapGesture { position in
        if let tapped = proxy.convert(position, from: .local) { drop(tapped) }
      }
      .accessibilityAction(named: localized("Drop a pin in the middle of the map")) {
        if let center { drop(center) }
      }
    }
  }

  private var controls: some View {
    VStack(spacing: 8) {
      note
      Button {
        send(model.ownPosition)
      } label: {
        HStack(spacing: 8) {
          if model.isLocating { ProgressView() }
          Text(localized("Share my location"))
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .disabled(model.ownPosition == nil)
      Button {
        send(model.pinnedPlace)
      } label: {
        Text(localized("Share this place"))
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
      .disabled(model.pinnedPlace == nil)
    }
    .controlSize(.large)
    .padding()
    .background(.bar)
  }

  @ViewBuilder private var note: some View {
    if model.access == .denied {
      Text(localized("Location access is off. Tap the map to share a place."))
        .textStyle(TextStyles.bodySmall)
        .multilineTextAlignment(.center)
      Button(localized("Open Settings")) {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
      }
    } else {
      if model.hasFailed {
        Text(localized("Your position could not be found."))
          .textStyle(TextStyles.bodySmall)
      } else if model.isApproximate {
        Text(localized("Approximate location: your position may be several kilometres off."))
          .textStyle(TextStyles.bodySmall)
          .multilineTextAlignment(.center)
      }
      if model.pin == nil {
        Text(localized("Tap the map to drop a pin."))
          .textStyle(TextStyles.bodySmall)
          .foregroundStyle(SurfaceColors.secondaryText)
      }
    }
  }

  private func coordinate(_ point: GeoPoint) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
  }

  private func drop(_ place: CLLocationCoordinate2D) {
    model.pin = GeoPoint(latitude: place.latitude, longitude: place.longitude)
  }

  private func centerOnFix() {
    guard let fix = model.fix else { return }
    camera = .region(
      MKCoordinateRegion(
        center: coordinate(fix.point), latitudinalMeters: 800, longitudinalMeters: 800))
  }

  private func send(_ location: LocationShare?) {
    guard let location else { return }
    dismiss()
    Task { await viewModel.send(location: location) }
  }
}
