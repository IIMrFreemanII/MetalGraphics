// The package entry: /design-sync bundles these as `window.MG`.

export { MGRoot, Glass, Icon, Divider, ScrollIndicator } from "./components/foundation";
export { AnimatedIcon, animatedGlyphs, glyphMeta, animatedIconSnippet, animatedIconRootVars } from "./components/motion";
export type { AnimatedGlyphName, AnimatedIconTrigger } from "./components/motion";
export { Button, Toggle, TextField, Picker, Slider, ProgressView, Stepper, DisclosureGroup, LabeledContent } from "./components/controls";
export { ListRow, KindBadge, Table, InsertionLine } from "./components/lists";
export {
  Form,
  Section,
  FormRow,
  Popover,
  Menu,
  MenuItem,
  MenuSeparator,
  Tooltip,
  Scrim,
  Sheet,
  Alert,
  ConfirmationDialog,
  Sidebar,
  SidebarLink,
  NavigationBar,
} from "./components/containers";
export { DockTabBar, DockTab, DockGap } from "./components/dock";
export { CodeEditor, FindBar, ToggleChip, CompletionList, StatusBar } from "./components/editor";
export { Window, TitleBar, TrafficLights, FloatingPanel, DropMarkers, DropPreview } from "./components/chrome";
export { ColorWell, ColorPicker, ColorPickerPanel, DatePicker, CalendarView, TimePanel } from "./components/pickers";
export {
  ChatMessage,
  MarkdownText,
  ThinkingBlock,
  ToolCallCard,
  PlanChecklist,
  DiffView,
  ApprovalCard,
  ChoiceCard,
  InlinePrompt,
  ChatComposer,
  ReferenceChip,
  MentionPopup,
} from "./components/chat";
export type {
  ChatRole,
  MarkdownLinkStyle,
  ToolCallStatus,
  PlanItem,
  PlanItemStatus,
  DiffLine,
  DiffLineKind,
  ApprovalDecision,
  InlinePromptPhase,
  InlineValueRow,
  ReferenceChipState,
  MentionItem,
} from "./components/chat";
export { Chart, LineMark, AreaMark, BarMark, PointMark, RectMark, RuleMark, SectorMark, Sparkline, StatTile, Gauge, seriesColor } from "./components/charts";
export type { ChartProps, ChartSeries, ChartPoint, ChartCurve, ChartState, ChartScaleKind } from "./components/charts";
