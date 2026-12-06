import SwiftUI

/// The root of the app: the months as a ribbon, one panel for the selected month and the
/// storage line. The network is said once, in the chip at the top; changes that wait get their
/// own strip. The log lives in Settings. Every alert the engines raise surfaces here.
///
/// From the accessibility text sizes up the ribbon gives way to the months as a list, under the
/// panel rather than over it, so the selected month is the first thing on the screen.
struct HomeView: View {
    let model: HomeViewModel
    var openSettings: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var showsList: Bool { dynamicTypeSize.isAccessibilitySize && environment.isConfigured }

    /// The chart's own height; the ribbon adds the room its labels and ring need. Taller than
    /// the mockups' 130 pt: the bars are the screen's one picture, and the fill has to be
    /// readable on a month a fifth the size of the biggest.
    private let barHeight: CGFloat = 170

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HomeTopBar(model: model, openSettings: openSettings)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .id(Self.top)

                    if !showsList {
                        ribbon
                    }

                    if environment.isConfigured {
                        HomeHint(model: model)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)

                        QueueStrip(model: model)
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                    }

                    HomeStatusStrip(model: model)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)

                    HomeActivityLine()
                        .padding(.horizontal, 16)
                        .padding(.top, 10)

                    Group {
                        if environment.isConfigured {
                            HomeMonthPanel(model: model)
                                .skeleton(!model.hasLoaded)
                        } else {
                            HomeConnectPanel(openSettings: openSettings)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)

                    HomeStorageLine(model: model)
                        .padding(.horizontal, 16)
                        .padding(.top, 18)
                        .padding(.bottom, showsList ? 0 : 28)

                    if showsList {
                        MonthList(
                            model: model.ribbon,
                            selected: model.selectedMonth,
                            isPicking: model.isPicking,
                            onSelect: { month in
                                model.select(month)
                                // The panel is above the list: a row far down would change it out
                                // of sight.
                                withAnimation { proxy.scrollTo(Self.top, anchor: .top) }
                            },
                            onPick: { model.pick($0) },
                            onTogglePick: { model.togglePick($0) }
                        )
                        .skeleton(!model.hasLoaded)
                        .padding(.horizontal, 16)
                        .padding(.top, 18)
                        .padding(.bottom, 28)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: model.connection)
            }
        }
        .background(Theme.paper.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        // Hidden here, but a pushed screen's back button reads the parent's title.
        .navigationTitle("Months")
        .modifier(HomeLifecycle(model: model))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home")
    }

    /// The months as columns, or their shape while the database answers, or hollow before a
    /// server is set up.
    @ViewBuilder
    private var ribbon: some View {
        if environment.isConfigured, !model.hasLoaded {
            // The shape of a year while the database answers, never a blank strip.
            tuned(MonthRibbon(onboardingCounts: MonthCount.placeholders(today: model.today), today: model.today))
                .padding(.top, 10)
                .skeleton(true)
        } else if environment.isConfigured {
            tuned(MonthRibbon(
                model: model.ribbon,
                selected: model.selectedMonth,
                isPicking: model.isPicking,
                onSelect: { model.select($0) },
                onPick: { model.pick($0) },
                onTogglePick: { model.togglePick($0) }
            ))
            .padding(.top, 10)
        } else {
            tuned(MonthRibbon(onboardingCounts: [], today: model.today))
                .padding(.top, 10)
                .allowsHitTesting(false)
        }
    }

    private static let top = "home.top"

    /// The chart's height is decided here, and the ribbon has to be told: the frame around it
    /// was already this tall, and the bars were drawing at the ribbon's own default inside it,
    /// which left a blank band under the labels.
    private func tuned(_ ribbon: MonthRibbon) -> MonthRibbon {
        var ribbon = ribbon
        ribbon.barHeight = barHeight
        return ribbon
    }
}
