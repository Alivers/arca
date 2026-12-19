# Harbor macOS 27 Native & Liquid Glass Audit

Audit of `Sources/Harbor` against macOS 27 native conventions and Apple's Liquid Glass design system.

## Design Goals & Constraints

- **Preserve the Switchboard architecture and density:** keep the 3 collapsible columns (`01 Networks & Containers`, `02 Volumes & Images`, `03 Clusters & VMs`), the conditional Signal Trace bar, and the docked bottom Workbench Deck (`Min` / `Std` / `Tall`) with compact row heights and zero chunky boxes.
- **Preserve the Crisp palette in `Theme.swift`:** single blue accent (`sbAccent` / `sbFill`), near-white/near-black neutral ink (`>= 4.5:1`), no orange, red strictly for small fault glyphs and fault text. Every new color, material, or glass helper lives in `Theme.swift`.
- **Preserve all `HarborCore` & security invariants:** argv-only `Process` execution, pure Apple Container backend, official signed installers, no cluster-node lifecycle actions, and no new package dependencies (minimum remains macOS 27).
- **Convention changes argued below:** `AGENTS.md` currently documents `.hiddenTitleBar` + `WindowControls` (`AGENTS.md:83, 114`), fake `ZStack` modal overlays (`AGENTS.md:84`), and "no backdrop/glass machinery" (`AGENTS.md:125`). Proposals **P1**, **P2**, **P3**, and **P5** intentionally supersede those three flat-chrome conventions in favor of native macOS 27 toolbar chrome, Liquid Glass floating surfaces, native popovers/sheets/alerts/`Settings`, and vibrancy with `accessibilityReduceTransparency` fallbacks.

---

## Ranked Proposals

### P1: Unified macOS 27 toolbar with native traffic lights & Liquid Glass toolbar groups
- **What feels non-native today:**
  - `Sources/Harbor/HarborApp.swift:19` uses `.windowStyle(.hiddenTitleBar)` and `Sources/Harbor/RootView.swift:112` applies `.ignoresSafeArea()`.
  - `Sources/Harbor/Shell.swift:8-100` (`WindowControls`) hacks AppKit's `NSWindow.standardWindowButton(_:)` frame origins across 8 window notifications to keep traffic lights aligned inside a fake header bar.
  - `Sources/Harbor/SwitchboardHeader.swift:7-52` draws a flat 44 pt `Color.sbWell` strip with a manual `WindowDragArea` (`Sources/Harbor/Shell.swift:102-119`) and a hard 1 pt bottom divider.
  - As a result, Harbor misses macOS 27's unified toolbar chrome, automatic Liquid Glass toolbar capsules, native window-drag/double-click zoom behavior, inactive-window toolbar dimming, and automatic toolbar-over-content depth.
- **Native pattern to adopt:**
  - Replace `.windowStyle(.hiddenTitleBar)` with `.windowToolbarStyle(.unifiedCompact(showsTitle: false))` (keeping standard `.windowStyle(.automatic)` so AppKit manages traffic lights natively).
  - Move top-bar controls into a SwiftUI `.toolbar` modifier (`SwitchboardToolbar` `ToolbarContent`) using `ToolbarItem(placement: .navigation)` (Harbor title + Host fabric control + Health/Issues menu), `ToolbarItem(placement: .principal)` (inline `⌘K` command/filter capsule), `ToolbarSpacer(.flexible)`, and `ToolbarItemGroup(placement: .primaryAction)` (Changes, Disk reclaim, Appearance switcher, Legend `?`, and primary `+ New` CTA).
  - Use `.buttonStyle(.glassProminent)` on the primary `+ New` CTA and `.sharedBackgroundVisibility(.hidden)` on compound controls that supply their own tight glass capsule so macOS 27 groups adjacent toolbar items naturally without bloating the 1120 pt minimum width.
  - Remove `WindowControls` and `WindowDragArea` from the Switchboard header path.
- **Expected visual / UX effect:** Immediately gives Harbor an authentic macOS 27 titlebar/toolbar with native traffic lights, automatic Liquid Glass toolbar capsules, real system window-drag and full-screen behavior, and proper active/inactive window chrome.
- **Risk / cost:** **M** — medium layout verification required across `1120×700`, `1280×800`, and `1440×900` so toolbar items never clip or overflow into the overflow chevron.
- **Touches layout:** **Yes** (replaces the custom 44 pt top header band with the native macOS unified toolbar; 3 columns + Deck geometry unchanged).
- **Dependencies:** Independent base commit. (P3 attaches `.popover` modifiers to toolbar controls if P1 is applied.)

---

### P2: Liquid Glass floating surfaces, `GlassEffectContainer`, and soft scroll edge effects
- **What feels non-native today:**
  - There are zero uses of `.glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`, or `.scrollEdgeEffectStyle` anywhere in `Sources/Harbor/`.
  - Floating surfaces — workspace toast (`Sources/Harbor/SwitchboardColumns.swift:59-88`), conditional Signal Trace bar (`Sources/Harbor/SwitchboardColumns.swift:1607-1688`), collapsed 38 pt vertical column rails (`Sources/Harbor/SwitchboardColumns.swift:93-124`), and the `⌘K` Command dropdown (`Sources/Harbor/SwitchboardHeader.swift:785-859`) — use flat opaque `Color.sbSurface`/`sbWell` boxes with 1 pt borders and CSS-style shadows.
  - All three scrollable columns (`Sources/Harbor/SwitchboardColumns.swift:235, 680, 1130`) and scrollable Deck panes (`Sources/Harbor/SwitchboardDeck.swift:1940, 2112`) end abruptly at 1 pt dividers instead of softly diffusing scrolled content.
- **Native pattern to adopt:**
  - Add centralized Liquid Glass helpers in `Sources/Harbor/Theme.swift`: `sbGlassSurface(in:tint:interactive:)` using `.glassEffect(.regular.tint(...).interactive(...), in:)` wrapped in accessibility checks (`@Environment(\.accessibilityReduceTransparency)` falls back cleanly to Crisp opaque `sbSurface`/`sbWell`; `@Environment(\.colorSchemeContrast)` adds crisp structural hairlines when increased contrast is enabled).
  - Apply `GlassEffectContainer` and `.glassEffect` to floating workspace chrome: the floating toast capsule, the Signal Trace bar (floating glass strip with `GlassEffectContainer` over its trace link chips), collapsed vertical column rails, the `⌘K` command dropdown panel, and floating Deck utility pills.
  - Apply `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])` on the three column `ScrollView`s and Deck scrollable views so rows dissolve gently beneath sticky headers and the Deck seam.
- **Expected visual / UX effect:** Replaces flat web-like overlays with optical macOS 27 Liquid Glass refraction on floating elements and smooth scroll-edge diffusion across all three Switchboard columns while keeping dense list rows completely flat, calm, and legible.
- **Risk / cost:** **M** — requires contrast checks in both light and dark modes plus Reduce Transparency fallback.
- **Touches layout:** **No** (same heights, widths, and row density).
- **Dependencies:** Independent of P1.

---

### P3: Native macOS popovers, sheets, confirmations, and `Settings` scene
- **What feels non-native today:**
  - `HostFabricPopover` (`Sources/Harbor/RootView.swift:66-74`) and `LegendPopover` (`Sources/Harbor/RootView.swift:76-82`) are custom `ZStack` overlays positioned with hard-coded `.padding(.top, 42)` and a manual `Color.clear` dismissal backdrop (`Sources/Harbor/RootView.swift:49-64`), rather than native macOS popovers. They clip to the window bounds and lack macOS 27 Liquid Glass popover materials and arrows.
  - All 13 modal routes (`Sources/Harbor/RootView.swift:93-100, 136-247`) render inside a hand-drawn `SwitchboardModalOverlay` rectangle with a dark `Color.sbScrim`, a synthetic `"ESC ×"` close button (`Sources/Harbor/RootView.swift:230`), and manual AppKit first-responder restoration (`Sources/Harbor/Store.swift:1355-1376`).
  - `SwitchboardConfirmOverlay` (`Sources/Harbor/RootView.swift:102-106, 343-411`) draws another custom scrim box instead of native macOS alerts/confirmations, contradicting `Sources/Harbor/MenuBarView.swift:48-55` which calls `NSAlert().runModal()`.
  - Settings (`Sources/Harbor/HarborApp.swift:36-42`, `Sources/Harbor/EngineView.swift:520-678`) is presented as a fake modal overlay inside the main window instead of macOS's standard `Settings` scene, forcing the main window to open whenever the user presses `⌘,` or clicks `Settings…` from the menu bar.
- **Native pattern to adopt:**
  - Add a standard `Settings` scene (`Settings { SettingsView().environment(store) }`) in `Sources/Harbor/HarborApp.swift` and use `@Environment(\.openSettings)` in `MenuBarView.swift`, `HostFabricPopover`, and `HarborCommands` so `⌘,` opens a native macOS Settings window independently of the main Switchboard window.
  - Present `HostFabricPopover` and `LegendPopover` via native `.popover(isPresented:arrowEdge: .bottom)` attached to their trigger controls (removing `HostBarOriginXKey` and hard-coded top offsets).
  - Present `SheetRoute` modals via native `.sheet(item: $bindable.sheet)` with `.interactiveDismissDisabled(!route.dismissesOnBackdropTap)`, standard macOS sheet framing, and native close/Cancel actions (retiring `"ESC ×"` and the manual scrim).
  - Present `ConfirmationRequest` via native `.alert(_:isPresented:presenting:actions:message:)` (with `Button(request.confirmTitle, role: request.destructive ? .destructive : nil)`), unifying confirmations with macOS system conventions.
- **Expected visual / UX effect:** Every popover, modal sheet, confirmation alert, and the Settings window gains genuine macOS 27 Liquid Glass presentation, spring physics, arrow anchoring, out-of-window popover reach, and automatic Escape/focus/VoiceOver isolation.
- **Risk / cost:** **M** — touches presentation plumbing across `HarborApp.swift`, `RootView.swift`, `SwitchboardHeader.swift`, `MenuBarView.swift`, and `Store.swift`.
- **Touches layout:** **Yes** (popover/sheet/Settings presentation only; main Switchboard layout unchanged).
- **Dependencies:** Soft coordination with P1 in `SwitchboardHeader.swift` (where `.popover` attaches to toolbar items); cleanly revertable independently.

---

### P4: Fluid Liquid Glass segmented controls (`glassEffectID`) & spring motion
- **What feels non-native today:**
  - Every segmented control — Column 01 filter (`Sources/Harbor/SwitchboardColumns.swift:222-229`), Deck height presets (`Sources/Harbor/SwitchboardDeck.swift:107-113`), Deck sub-tabs (`Sources/Harbor/SwitchboardDeck.swift:370-377`), New sub-modes (`Sources/Harbor/SwitchboardDeck.swift:2079-2087`), and `AppearanceSegmentedControl` (`Sources/Harbor/SwitchboardHeader.swift:1199-1257`) — is a custom `HStack` of `SBSegmentButton` rectangles (`Sources/Harbor/Theme.swift:451-481`) with flat 4 pt corners and instant state snapping.
  - Column collapse/expand (`Sources/Harbor/SwitchboardColumns.swift:20-55`), Deck height transitions (`Sources/Harbor/SwitchboardDeck.swift:12-18`), and Signal Trace bar appearance (`Sources/Harbor/RootView.swift:42`) either jump abruptly or use a rigid `.easeOut(duration: 0.14)`.
  - Numeric counters (running count, fault badge, reclaimable bytes) jump without `.contentTransition(.numericText())`.
- **Native pattern to adopt:**
  - Upgrade segmented controls in `Sources/Harbor/Theme.swift` with a shared `GlassEffectContainer`, `@Namespace`, `.glassEffect(.regular.interactive(), in: Capsule())`, and `.glassEffectID(_:in:)` (paired with `.matchedGeometryEffect` when `accessibilityReduceTransparency` is on) so the active segment pill glides fluidly between options while preserving Harbor's exact 22 pt height and compact horizontal footprint.
  - Adopt subtle macOS 27 springs (`.snappy(duration: 0.22, extraBounce: 0.02)` / `.smooth(duration: 0.22)`) gated by `@Environment(\.accessibilityReduceMotion)` for column collapse/expand, Deck `Min`/`Std`/`Tall` height changes, and Signal Trace bar reveal/dismiss.
  - Apply `.contentTransition(.numericText())` on live counts and disk reclaim labels.
- **Expected visual / UX effect:** Segmented switchers and panel transitions feel fluid and physically responsive like macOS 27 System Settings and Finder, without enlarging any control or adding visual clutter.
- **Risk / cost:** **S–M** — concentrated in `Theme.swift` plus targeted animation modifiers in `RootView.swift`, `SwitchboardColumns.swift`, `SwitchboardDeck.swift`, and `SwitchboardHeader.swift`.
- **Touches layout:** **No**.
- **Dependencies:** Independent (complements P2; shares `Theme.swift` reduce-transparency awareness if present).

---

### P5: Concentric corner radii (`ConcentricRectangle` / `containerShape`) & vibrant material depth
- **What feels non-native today:**
  - Containers across `Theme.swift:481, 539, 616, 639, 694`, `Components.swift:241, 297, 344`, `SwitchboardColumns.swift:78, 118, 709`, and `SwitchboardDeck.swift:188, 2004` use hard-coded small radii (`3`–`8` pt) in `RoundedRectangle`, ignoring macOS 27's larger window corner radius and concentric corner math.
  - Structural chrome surfaces — collapsed column rails (`SwitchboardColumns.swift:118`), the docked Workbench Deck tab bar (`SwitchboardDeck.swift:121-127`), empty-state wells (`SwitchboardColumns.swift:709, 756`), and form sections (`Components.swift:297`) — are flat opaque fills with zero vibrancy (`Material`) or inactive-window visual response.
- **Native pattern to adopt:**
  - Adopt `ConcentricRectangle(corners: .concentric(minimum: ...), isUniform: true)` and `.containerShape(.rect(cornerRadius: ...))` for nested Switchboard chrome (collapsed rails, cards, form sections, Deck utility cards, host tiles, and interactive rows) so inner radii harmonize automatically with outer containers and the macOS 27 window frame.
  - Add vibrancy-backed chrome surface modifiers in `Theme.swift` (`.background(.bar)` / `.ultraThinMaterial` composited softly with Crisp palette tokens when `accessibilityReduceTransparency == false`, falling back to opaque `sbWell`/`sbSurface` when Reduce Transparency is enabled) for the Workbench Deck chrome bar and collapsed vertical rails.
- **Expected visual / UX effect:** Softens the sharp CSS-box aesthetic into cohesive macOS 27 geometry with subtle window-depth vibrancy on structural chrome while preserving crisp contrast on text and data rows.
- **Risk / cost:** **S–M** — localized to `Theme.swift`, `Components.swift`, `SwitchboardColumns.swift`, and `SwitchboardDeck.swift`.
- **Touches layout:** **No**.
- **Dependencies:** Independent (complements P2).

---

### P6: SF Symbols adoption, hierarchical rendering modes, and symbol effects
- **What feels non-native today:**
  - `Sources/Harbor/Theme.swift:225-336` hand-draws 11 custom `Path` icons (`SBIconShape`) with a fixed `1.35` stroke width (`container`, `network`, `volume`, `image`, `cluster`, `node`, `machine`, `builder`, `engine`, `dns`, `registry`).
  - Over a dozen buttons use raw Unicode text (`"×"`, `"▾"`, `"«"`, `"»"`) in `SwitchboardHeader.swift:145, 349`, `SwitchboardColumns.swift:24, 38, 49, 100, 152`, `SwitchboardDeck.swift:185`, `FormSheets.swift:415`, and `Components.swift:267` instead of SF Symbols.
  - `MenuBarView.swift:9-46` renders plain text menu items without standard macOS menu iconography (`Label(..., systemImage:)`).
  - None of the app's `Image(systemName:)` views use `.symbolRenderingMode(.hierarchical)` or `.contentTransition(.symbolEffect(.replace))`.
- **Native pattern to adopt:**
  - Replace `SBIconShape`'s hand-drawn vectors inside `SBIcon` (`Theme.swift`) with optically matched SF Symbols (`shippingbox`, `network`, `cylinder`, `square.stack.3d.up`, `point.3.connected.trianglepath.dotted`, `hexagon`, `desktopcomputer`, `hammer`, `cpu`, `globe`, `key`) rendered with `.symbolRenderingMode(.hierarchical)` and weights matched to SF Pro 13 pt.
  - Replace raw Unicode control characters (`"×"`, `"▾"`, `"«"`, `"»"`) with crisp SF Symbols (`xmark`, `chevron.down`, `chevron.left.2`, `chevron.right.2`) and add `.contentTransition(.symbolEffect(.replace))` on stateful toggles (fold chevrons, trace toggle).
  - Add crisp `Label(..., systemImage:)` icons to `MenuBarContent` (`MenuBarView.swift`) for engine and container actions.
- **Expected visual / UX effect:** Unified Apple optical stroke weight, crisp Retina alignment at every size, hierarchical depth, and native macOS symbol transitions across columns, tabs, and the menu bar extra.
- **Risk / cost:** **S** — low-risk visual upgrade across `Theme.swift`, `SwitchboardColumns.swift`, `SwitchboardHeader.swift`, `SwitchboardDeck.swift`, `MenuBarView.swift`, `FormSheets.swift`, and `Components.swift`.
- **Touches layout:** **No**.
- **Dependencies:** Independent.

---

### P7: Keyboard focus rings, accessibility environment support, and semantic typography
- **What feels non-native today:**
  - `Sources/Harbor/Shell.swift:161` explicitly strips keyboard focus rings with `.focusEffectDisabled()`.
  - Custom `SBButtonStyle` (`Sources/Harbor/Theme.swift:373-449`) and `.buttonStyle(.plain)` row buttons (`Sources/Harbor/SwitchboardColumns.swift:380-405`) suppress native AppKit focus rings, making Full Keyboard Access (`Tab`, `Space`, arrow keys) visually invisible on most Switchboard controls.
  - There are zero reads of `@Environment(\.accessibilityReduceTransparency)`, `@Environment(\.colorSchemeContrast)`, or `@Environment(\.accessibilityReduceMotion)` in `Sources/Harbor/`.
  - `SBFont` (`Sources/Harbor/Theme.swift:96-116`) hard-codes fixed point sizes (`13`, `12`, `11.5`, `11`, `10.5`) instead of semantic macOS text styles (`.body` = 13 pt, `.callout` = 12 pt, `.subheadline` = 11 pt, `.caption` = 10 pt) that preserve default density while scaling with accessibility text preferences.
- **Native pattern to adopt:**
  - Remove `.focusEffectDisabled()` from `SelectableRows` (`Shell.swift:161`) and add `@FocusState` / `@Environment(\.isFocused)` focus ring rendering in `SBButtonStyle` and Switchboard row modifiers using `sbAccentLine` / native focus effects.
  - Wire `@Environment(\.colorSchemeContrast)` into `Theme.swift` structural borders/hairlines (`sbHairline`/`sbBorder` sharpen under `.increased` contrast) alongside `accessibilityReduceTransparency` and `accessibilityReduceMotion`.
  - Express `SBFont` via macOS semantic text styles (`.body.weight(.medium)`, `.callout`, `.subheadline`, `.caption`, with `.monospaced()` / `.monospacedDigit()`) so the default macOS metrics stay identical to Harbor's 13/12/11 pt scale while participating in system accessibility sizing.
- **Expected visual / UX effect:** Predictable macOS keyboard focus visibility, first-class support for macOS Accessibility settings (Reduce Transparency, Increase Contrast, Reduce Motion, larger text), and zero density regression at default settings.
- **Risk / cost:** **S–M** — touches `Theme.swift`, `Shell.swift`, and row focus wiring.
- **Touches layout:** **No** (default macOS text-style point sizes match Harbor's current 13/12/11 pt scale).
- **Dependencies:** Independent (complements P2 and P4).

---

### P8: Native `.searchable(placement: .toolbar)` command bar & anchored Liquid Glass suggestions
- **What feels non-native today:**
  - `Sources/Harbor/SwitchboardHeader.swift:113-179` builds a custom `TextField` box with a hand-placed magnifying glass, literal `"×"` clear button, and a `ZStack` dropdown (`CommandDropdownOverlay`, `Sources/Harbor/RootView.swift:84-90`) positioned at a fixed top offset rather than using macOS 27's native toolbar search field.
- **Native pattern to adopt:**
  - Adopt `.searchable(text: $bindable.commandQuery, isPresented: ..., placement: .toolbar, prompt: "Find or run a command (e.g. run nginx on 8080)")` paired with `.searchSuggestions` (or a Liquid Glass popover anchored to the search field for Harbor's rich `$ container …` preview card with inline port plugs and Logs/Shell buttons, where standard `.searchSuggestions` rows are too restrictive).
- **Expected visual / UX effect:** The `⌘K` search/command field becomes an authentic macOS 27 Liquid Glass toolbar search capsule with native clear button, focus ring, and collapse behavior at narrow widths.
- **Risk / cost:** **M–L** — requires reconciling Harbor's custom `↑`/`↓`/`↵` command-starter keyboard navigation and multi-button result rows with SwiftUI `.searchable` focus/suggestion APIs.
- **Touches layout:** **Yes** (toolbar search field placement and suggestion anchoring).
- **Dependencies:** Depends on **P1** (Unified macOS 27 toolbar).

---

### P9: Resizable `VSplitView` Workbench Deck, `backgroundExtensionEffect`, and rich MenuBarExtra popover
- **What feels non-native today:**
  - `WorkbenchDeckView` (`Sources/Harbor/SwitchboardDeck.swift:12-18`) is restricted to three discrete height presets (`Min` / `Std` / `Tall`) with no interactive drag resize handle, unlike Xcode's Debug Area or Console.
  - Collapsed column rails and edge chrome do not use `.backgroundExtensionEffect()` to extend background ambience cleanly beneath floating glass regions.
  - `MenuBarExtra` (`Sources/Harbor/HarborApp.swift:23-27`, `Sources/Harbor/MenuBarView.swift`) uses `.menu` style and `NSAlert().runModal()` (`MenuBarView.swift:49-54`) rather than a Liquid Glass `.window` style popover (or native SwiftUI confirmation) for quick telemetry and one-click actions.
- **Native pattern to adopt:**
  - Introduce an interactive vertical split divider (SwiftUI `VSplitView` or draggable splitter bound to `Store` height with `Min`/`Std`/`Tall` quick-snap buttons) between the Columns stage and the Workbench Deck, and apply `.backgroundExtensionEffect()` on edge glass chrome where content scrolls behind it.
  - Optionally offer a compact Liquid Glass `MenuBarExtra` `.window` popover (or retain `.menu` with native SwiftUI confirmations and SF Symbol `Label`s if minimal footprint is preferred).
- **Expected visual / UX effect:** Smooth Xcode-style resizable bottom Deck and seamless macOS 27 edge glass blending.
- **Risk / cost:** **L** — affects height persistence, `SnapshotHook.swift` deterministic Deck sizing, and menu bar window ergonomics.
- **Touches layout:** **Yes** (vertical split sizing between Columns and Deck).
- **Dependencies:** Independent of P1–P6; pairs naturally with P2 and P5.

---

## Prototype Plan & Commit Independence

The top 6 proposals (**P1–P6**) are planned for prototyping as separate commits in order (`P1` through `P6`), keeping each commit independently revertable with `git revert` where possible:

| Proposal | Prototype? | Primary Files | Revert Independence |
| --- | --- | --- | --- |
| **P1** Unified macOS 27 toolbar | Yes | `HarborApp.swift`, `RootView.swift`, `SwitchboardHeader.swift`, `Shell.swift`, `AGENTS.md` | Base commit; P3 attaches popovers to P1's toolbar items |
| **P2** Liquid Glass floating surfaces & scroll edges | Yes | `Theme.swift`, `SwitchboardColumns.swift`, `SwitchboardDeck.swift`, `SwitchboardHeader.swift`, `AGENTS.md` | Independent of P1 |
| **P3** Native popovers, sheets, alerts & `Settings` scene | Yes | `HarborApp.swift`, `RootView.swift`, `SwitchboardHeader.swift`, `MenuBarView.swift`, `Store.swift`, `AGENTS.md` | Independent revert on top of P1 |
| **P4** Fluid Liquid Glass segments & spring motion | Yes | `Theme.swift`, `SwitchboardColumns.swift`, `SwitchboardDeck.swift`, `SwitchboardHeader.swift`, `RootView.swift`, `AGENTS.md` | Independent (shares `Theme.swift` glass tokens with P2) |
| **P5** Concentric corners & vibrant material depth | Yes | `Theme.swift`, `Components.swift`, `SwitchboardColumns.swift`, `SwitchboardDeck.swift`, `AGENTS.md` | Independent |
| **P6** SF Symbols, hierarchical rendering & effects | Yes | `Theme.swift`, `SwitchboardColumns.swift`, `SwitchboardHeader.swift`, `SwitchboardDeck.swift`, `MenuBarView.swift`, `FormSheets.swift`, `Components.swift`, `AGENTS.md` | Independent |
| **P7** Focus rings, accessibility & semantic text styles | Proposed (Reduce Transparency / Contrast / Motion wired in P2/P4/P5) | `Theme.swift`, `Shell.swift`, `SwitchboardColumns.swift` | Independent |
| **P8** Native `.searchable` toolbar field | Proposed | `SwitchboardHeader.swift`, `RootView.swift`, `Store.swift` | Depends on P1 |
| **P9** Resizable `VSplitView` Deck & `backgroundExtensionEffect` | Proposed | `RootView.swift`, `SwitchboardDeck.swift`, `MenuBarView.swift` | Independent |
