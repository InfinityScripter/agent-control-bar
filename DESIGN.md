# Agent Control Bar design

The menu-bar panel answers three questions in a glance. Which conversation needs attention? How much quota is left, and when will it reset? Can this agent reach its tools? The first click should either take the user to the right place or reveal a useful next step in the same panel.

## Choose a native layout

Use [Apple HIG layout](https://developer.apple.com/design/human-interface-guidelines/layout), [macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos), [typography](https://developer.apple.com/design/human-interface-guidelines/typography) and [accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) for the platform behavior. Keep the menu material, native system font, standard controls, keyboard behavior and screen-reader labels.

These principles from the [six-system design exercise](https://x.com/Jackmudr/status/2136139188940710142) fit this small, dense surface.

| Reference | Application here |
| --- | --- |
| [Fluent 2 layout](https://fluent2.microsoft.design/layout) and [Carbon spacing](https://carbondesignsystem.com/building-blocks/foundations/spacing/overview) | Use a 4 pt rhythm with smaller steps inside compact controls. Related metadata sits closer than adjacent groups. |
| [Atlassian spacing](https://atlassian.design/foundations/spacing/) | Name shared values by role. Change the role in the theme to adjust every consumer. |
| [Material 3 adaptive layouts](https://m3.material.io/foundations/layout/canonical-examples/overview) and [Android guidance](https://developer.android.com/develop/ui/compose/layouts/adaptive/canonical-layouts) | Respond to available space. Keep the selected agent and the expanded row when the layout changes. |
| [Ant Design layout](https://ant.design/docs/spec/layout/) | Fix outer gutters and action columns. Give names and bars the remaining space. A single column fits a menu-bar window. |

## Reading order and action

- **Sessions.** Order groups by attention, work and rest. A blocking permission has text, a leading mark and a warm surface. An optional question gets a separate label while its activity and clock continue. Keep approval separate from opening or expanding a row. Give the name up to two lines. Shorten the branch before the status or clock. Provide the full name, branch, folder and action on hover.
- **Destinations.** Open the recorded thread or app. A row with no recorded destination says so and opens details. Keep a useful copy action when a path or a resume command is available. Removing a status from the list must remain distinct from ending the conversation.
- **Limits.** Use the same remaining fraction in the provider switcher and in the active view. At zero, show `0%` and no solid fill. The compact switcher track is empty. A detailed bar can still hatch the spent portion until reset. A positive remainder has at least one device pixel of fill. Keep the reset time, freshness and the full percentage legible. Use color on the bar with a textual figure. A context percentage in a session measures context used, a different quantity.
- **MCP.** Keep checking, no agents, no results, authentication and failure distinct. Only display connection counts with a denominator. The configuration action follows the visible agents. A failure explains the next action. Give switches and icon buttons specific accessible names.
- **Other surfaces.** Use native grouped controls for Settings. Preserve each window’s existing typography and geometry roles. Keep the app icon palette separate from the adaptive menu colors.

## Shared measurements

Use [PanelTheme](Sources/PanelTheme.swift) and [PanelLayout](Sources/Model/PanelLayout.swift). Values below are macOS points. Reuse an existing component first. Introduce a new shared role only when the existing roles do not describe the relationship. Keep optical offsets, symbol sizes and device-pixel rounding with the drawing they serve.

| Role | Points |
| --- | --- |
| `tight`, `inlineGap`, `controlGap`, `itemGap`, `rowInset`, `sectionGap` | 2, 4, 6, 8, 10, 12 |
| Outer `pad` | 9 on either edge, shared across sections |
| `segmentCorner`, `controlCorner`, `wellCorner`, `cardCorner`, `corner` | 6, 7, 8, 10, 13 |
| `name`, `body`, `detail`, `caption` | 13 medium, 12, 11, 10. Use monospaced digits for changing figures. |
| `controlSize` | 22 minimum for custom icon buttons. Put the hit area on the button label. |
| `minimumWidth`, `standardWidth`, `screenInset` | 280, 300, 8 at each screen edge |

The window and SwiftUI view share the same snapshot width. Read the numeric `boxWidth` from `~/.claude/control-bar/uiconfig.json`. Missing, malformed, boolean and nonpositive values use 300. Clamp a positive request to the usable range of the current display. Its visible width takes precedence on an exceptionally small display. Cache the request, then recompute the width when the screen changes.

Use intrinsic fit inside that range. At 280 pt keep the status, figures and controls. At 300 pt preserve the familiar footprint. At 340 and 420 pt let the names and bars grow. Avoid resizing the panel in response to a ticking clock. Keep the tabs and footer reachable. Scroll the measured list and allow the summary to scroll separately only when it would run off the screen. Wrap recovery instructions.

For the Usage window keep its existing UsageTheme. In the panel, [LimitsStripLayout](Sources/Model/LimitsStrip.swift) owns the column budgets and the switch to compact provider tabs. Keep that calculation in sync with the rendered rows.

## Check a change

Follow the [project design skill](.agents/skills/agent-control-bar-design/SKILL.md) before and after modifying a view. Run the following from the repository root on macOS with the Swift compiler.

```sh
./tools/render-panel.sh build/panel-preview
```

The command compiles a separate preview executable, renders the real `PanelView` from synthetic snapshots and writes light and dark 2× PNGs. It checks fitted width, stable height, nonblank content and the missing-window action. It creates no status item, controller, backend or live account session. Use a fresh folder for each comparison.

Use the [280 pt example](docs/screenshots/panel-compact.png) to compare a blocking request with a question that leaves the agent running.

Inspect the images at display size. Check the reading order, baselines, spacing, truncation, action targets, warning copy and scrolling boundary. In History, verify the full date and source at each width with a long title and branch, then find Refresh after a failed load. Expand session statistics and check line changes, uncommitted files and a failed MCP server. Keep text readable independently of status colors. Compare the same scene in both appearances. Aim for 4.5:1 for functional text and 3:1 for meaningful graphical controls against the immediate surface. Use system foregrounds with a shape or label for every state. Honor Reduce Motion. Fix problems and render again.

An offscreen image cannot verify live wallpaper blur, VoiceOver speech, keyboard focus in another app, or system permissions. Check the relevant interaction on a test Mac when available and record any gaps. Use the project CI commands for model checks and a normal app build as well.

## App icon

Знак приложения — светлая клавиша со знаком терминала `>_` на фоне цвета индиго. Наклон и тень подчёркивают форму клавиши, видимую даже в списке файлов Finder.

- **Индиго** задаёт фон плитки и цвет символа `>_`.
- **Слоновая кость** выделяет поверхность клавиши.
- **Коралловый** выделяет индикатор на передней грани.

В самой панели агенты сохраняют свои цвета и значки. Фон панели использует адаптивные системные цвета macOS.

* **Иконка приложения.** Крупный знак терминала на лицевой поверхности остаётся различимым при уменьшении. Короткая светящаяся полоска акцентирует переднюю грань.

Клавиша размещена по центру с небольшим наклоном против часовой стрелки. По краям плитки остаётся свободное место для системного скругления.

## Подготовка иконки для macOS

`assets/AppIcon.icns` — ресурс, который `build.sh` копирует в приложение. Набор содержит иконки 128, 256 и 512 pt в обычном и удвоенном разрешении. Для растров до 512 пикселей используется рисунок со скруглениями и прозрачными полями из `assets/AppIcon.png`. Для 1024 × 1024 используется `assets/AppIcon-macos.png`. В нём фон цвета индиго доходит до края, а внешний контур скругляет macOS.

Размеры 16 и 32 pt система выводит из большого изображения. На macOS 26.7.3 отдельные маленькие ресурсы с прозрачными полями дали широкую светлую рамку вокруг рисунка в Finder.

При замене ресурса проверьте системную иконку собранного приложения и изображения 16 × 16 и 32 × 32 на светлом и тёмном фоне.
