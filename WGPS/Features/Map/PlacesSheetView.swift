import CoreLocation
import SwiftUI
import UIKit
import WGPSCore

/// Unified dark-glass Places & Saved Routes library sheet (Favorites, Recents, Saved Routes).
struct PlacesSheetView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case favorites = "Favorites"
        case recents = "Recents"
        case routes = "Saved Routes"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .favorites: return L10n.tr("places.tab.favorites")
            case .recents: return L10n.tr("places.tab.recents")
            case .routes: return L10n.tr("places.tab.routes")
            }
        }
    }

    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    var onSelectPlace: (SavedPlace) -> Void
    var onRouteToPlace: (SavedPlace) -> Void
    var onSelectSavedRoute: (SavedRoute) -> Void

    @State private var selectedTab: Tab = .favorites
    @State private var placeToRename: SavedPlace?
    @State private var renameText = ""

    var body: some View {
        let _ = appLanguageRaw
        NavigationStack {
            VStack(spacing: 0) {
                Picker(L10n.tr("places.library"), selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)

                List {
                    switch selectedTab {
                    case .favorites:
                        favoritesContent
                    case .recents:
                        recentsContent
                    case .routes:
                        savedRoutesContent
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle(L10n.tr("places.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selectedTab == .recents && !session.recents.isEmpty {
                        Button(L10n.tr("common.clear"), role: .destructive) {
                            session.clearRecents()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("common.done")) { dismiss() }
                        .foregroundStyle(WGPSTheme.mint)
                }
            }
            .alert(L10n.tr("places.rename_title"), isPresented: Binding(
                get: { placeToRename != nil },
                set: { if !$0 { placeToRename = nil } }
            )) {
                TextField(L10n.tr("common.name"), text: $renameText)
                Button(L10n.tr("common.cancel"), role: .cancel) {
                    placeToRename = nil
                }
                Button(L10n.tr("common.save")) {
                    if let place = placeToRename {
                        session.renameFavorite(place, to: renameText)
                    }
                    placeToRename = nil
                }
            } message: {
                Text(L10n.tr("places.rename_message"))
            }
        }
    }

    // MARK: - Favorites

    @ViewBuilder
    private var favoritesContent: some View {
        if session.favorites.isEmpty {
            emptyState(
                icon: "star",
                title: L10n.tr("places.empty.favorites_title"),
                detail: L10n.tr("places.empty.favorites_detail")
            )
        } else {
            Section {
                ForEach(session.favorites) { place in
                    placeRow(place, isStarred: true)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                session.removeFavorite(place)
                            } label: {
                                Label(L10n.tr("common.delete"), systemImage: "trash.fill")
                            }
                            Button {
                                placeToRename = place
                                renameText = place.name
                            } label: {
                                Label(L10n.tr("common.rename"), systemImage: "pencil")
                            }
                            .tint(.gray)
                        }
                }
            }
        }
    }

    // MARK: - Recents

    @ViewBuilder
    private var recentsContent: some View {
        if session.recents.isEmpty {
            emptyState(
                icon: "clock",
                title: L10n.tr("places.empty.recents_title"),
                detail: L10n.tr("places.empty.recents_detail")
            )
        } else {
            Section {
                ForEach(session.recents) { place in
                    placeRow(place, isStarred: session.isFavorite(place.coordinate))
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                session.removeRecent(place)
                            } label: {
                                Label(L10n.tr("common.delete"), systemImage: "trash.fill")
                            }
                        }
                }
            }
        }
    }

    // MARK: - Saved Routes

    @ViewBuilder
    private var savedRoutesContent: some View {
        if session.savedRoutes.isEmpty {
            emptyState(
                icon: "point.topleft.down.to.point.bottomright.curvepath",
                title: L10n.tr("places.empty.routes_title"),
                detail: L10n.tr("places.empty.routes_detail")
            )
        } else {
            Section {
                ForEach(session.savedRoutes) { route in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelectSavedRoute(route)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: route.mode.sfSymbol)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(WGPSTheme.mintInk)
                                .frame(width: 36, height: 36)
                                .background(WGPSTheme.mint, in: Circle())

                            VStack(alignment: .leading, spacing: 3) {
                                Text(route.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(L10n.tr("planner.saved_route_meta", route.mode.localizedName, route.waypoints.count))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: "play.circle.fill")
                                .font(.title3)
                                .foregroundStyle(WGPSTheme.mint)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            session.removeSavedRoute(route.id)
                        } label: {
                            Label(L10n.tr("common.delete"), systemImage: "trash.fill")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Row & Empty State Helpers

    private func placeRow(_ place: SavedPlace, isStarred: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSelectPlace(place)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(place.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(CoordinateParser.formatDecimal(place.coordinate.geoCoordinate, precision: 5))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                session.toggleFavorite(name: place.name, coordinate: place.coordinate)
            } label: {
                Image(systemName: isStarred ? "star.fill" : "star")
                    .font(.subheadline)
                    .foregroundStyle(isStarred ? WGPSTheme.amber : .secondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isStarred ? L10n.tr("places.remove_favorite_a11y") : L10n.tr("places.add_favorite_a11y"))

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onRouteToPlace(place)
                dismiss()
            } label: {
                Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(WGPSTheme.mint)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("places.route_to_a11y", place.name))
        }
        .padding(.vertical, 2)
    }

    private func emptyState(icon: String, title: String, detail: String) -> some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(WGPSTheme.mint.opacity(0.8))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }
}
