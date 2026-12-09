import { React, cx, hue, type Common } from "../react";
import { Icon } from "./foundation";
import { AnimatedIcon } from "./motion";
import { Button, TextField } from "./controls";
import { KindBadge, ListRow } from "./lists";
import { Popover } from "./containers";

// The chat components: a conversation with an agent. Each mirrors a Swift type of the same name.

// ── ChatMessage ─────────────────────────────────────────────────────────

export type ChatRole = "user" | "assistant" | "system";

/**
 * One message of a conversation. `user` sits on a `fill` card (radius 10, padding 10); `assistant`
 * has no background; `system` is a centred tertiary note with no header. `dimmed` is half opacity.
 * Mirrors `ChatMessage`, `ChatRole`.
 */
export function ChatMessage({
  role: r,
  title,
  detail,
  dimmed = false,
  state,
  className,
  style,
  children,
}: Common & { role: ChatRole; title: string; detail?: string; dimmed?: boolean }) {
  return (
    <div className={cx("mg-chat-message", `mg-chat-message--${r}`, className)} data-state={state} data-dimmed={dimmed ? "" : undefined} style={style}>
      {r !== "system" && (
        <div className="mg-chat-message__header">
          <span className="mg-chat-message__title">{title}</span>
          {detail && <span className="mg-chat-message__detail">{detail}</span>}
        </div>
      )}
      <div className="mg-chat-message__body">{children}</div>
    </div>
  );
}

// ── MarkdownText ────────────────────────────────────────────────────────

export interface MarkdownLinkStyle {
  /** A palette hue name. */
  hue: string;
  struck?: boolean;
  help?: string;
}

function renderInline(text: string, links: Record<string, MarkdownLinkStyle> | undefined, hovered: string | undefined, keyBase: string): React.ReactNode[] {
  const out: React.ReactNode[] = [];
  const pattern = /`([^`]+)`|\*\*([^*]+)\*\*|\*([^*]+)\*|\[([^\]]+)\]\(([^)\s]+)\)/g;
  let last = 0;
  let n = 0;
  for (let m = pattern.exec(text); m; m = pattern.exec(text)) {
    if (m.index > last) out.push(text.slice(last, m.index));
    const key = `${keyBase}-${n++}`;
    if (m[1] !== undefined) out.push(<code key={key} className="mg-markdown__code">{m[1]}</code>);
    else if (m[2] !== undefined) out.push(<strong key={key}>{renderInline(m[2], links, hovered, key)}</strong>);
    else if (m[3] !== undefined) out.push(<em key={key}>{renderInline(m[3], links, hovered, key)}</em>);
    else {
      const url = m[5];
      const styled = links?.[url];
      out.push(
        <a
          key={key}
          className="mg-markdown__link"
          href={url}
          title={styled?.help}
          data-styled={styled ? "" : undefined}
          data-struck={styled?.struck ? "" : undefined}
          data-hovered={hovered === url ? "" : undefined}
          style={styled ? ({ "--link-hue": hue(styled.hue) } as React.CSSProperties) : undefined}
        >
          {m[4]}
        </a>,
      );
    }
    last = m.index + m[0].length;
  }
  if (last < text.length) out.push(text.slice(last));
  return out;
}

type Block =
  | { kind: "p"; text: string }
  | { kind: "h"; level: number; text: string }
  | { kind: "code"; text: string }
  | { kind: "quote"; text: string }
  | { kind: "list"; ordered: boolean; items: { text: string; children: string[] }[] };

function parseBlocks(markdown: string): Block[] {
  const lines = markdown.replace(/\r\n/g, "\n").split("\n");
  const blocks: Block[] = [];
  let para: string[] = [];
  const flush = () => {
    if (para.length) blocks.push({ kind: "p", text: para.join(" ") });
    para = [];
  };
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.trimStart().startsWith("```")) {
      flush();
      const body: string[] = [];
      for (i++; i < lines.length && !lines[i].trimStart().startsWith("```"); i++) body.push(lines[i]);
      blocks.push({ kind: "code", text: body.join("\n") });
      continue;
    }
    const heading = /^(#{1,3})\s+(.*)$/.exec(line);
    if (heading) {
      flush();
      blocks.push({ kind: "h", level: heading[1].length, text: heading[2] });
      continue;
    }
    if (/^>\s?/.test(line)) {
      flush();
      const body = [line.replace(/^>\s?/, "")];
      while (i + 1 < lines.length && /^>\s?/.test(lines[i + 1])) body.push(lines[++i].replace(/^>\s?/, ""));
      blocks.push({ kind: "quote", text: body.join(" ") });
      continue;
    }
    const item = /^(\s*)([-*]|\d+\.)\s+(.*)$/.exec(line);
    if (item) {
      flush();
      const ordered = /\d/.test(item[2]);
      const items: { text: string; children: string[] }[] = [];
      for (; i < lines.length; i++) {
        const m = /^(\s*)([-*]|\d+\.)\s+(.*)$/.exec(lines[i]);
        if (!m) break;
        if (m[1].length >= 2 && items.length) items[items.length - 1].children.push(m[3]);
        else items.push({ text: m[3], children: [] });
      }
      i--;
      blocks.push({ kind: "list", ordered, items });
      continue;
    }
    if (line.trim() === "") flush();
    else para.push(line.trim());
  }
  flush();
  return blocks;
}

/**
 * Markdown as the chat shows it: paragraphs, `#`/`##`/`###` headings, `-`/`*`/`1.` lists (one nesting
 * level), fenced code, inline code, bold, italic, links and `>` quotes. `links` styles a URL: its hue,
 * medium weight, no underline (underlined while `hoveredLink`); `struck` for a dead target. An unstyled
 * link is the accent, underlined. Mirrors `MarkdownText`, `MarkdownLinkStyle`.
 */
export function MarkdownText({
  markdown,
  links,
  hoveredLink,
  className,
  style,
}: Common & { markdown: string; links?: Record<string, MarkdownLinkStyle>; hoveredLink?: string }) {
  const inline = (t: string, k: string) => renderInline(t, links, hoveredLink, k);
  return (
    <div className={cx("mg-markdown", className)} style={style}>
      {parseBlocks(markdown).map((b, i) => {
        const k = `b${i}`;
        switch (b.kind) {
          case "h":
            return <div key={k} className={`mg-markdown__h mg-markdown__h${b.level}`} role="heading" aria-level={b.level}>{inline(b.text, k)}</div>;
          case "code":
            return <pre key={k} className="mg-markdown__block">{b.text}</pre>;
          case "quote":
            return <blockquote key={k} className="mg-markdown__quote">{inline(b.text, k)}</blockquote>;
          case "list": {
            const Tag = b.ordered ? "ol" : "ul";
            return (
              <Tag key={k} className="mg-markdown__list">
                {b.items.map((it, j) => (
                  <li key={j}>
                    {inline(it.text, `${k}-${j}`)}
                    {it.children.length > 0 && (
                      <ul className="mg-markdown__list">
                        {it.children.map((c, n) => <li key={n}>{inline(c, `${k}-${j}-${n}`)}</li>)}
                      </ul>
                    )}
                  </li>
                ))}
              </Tag>
            );
          }
          default:
            return <p key={k} className="mg-markdown__p">{inline(b.text, k)}</p>;
        }
      })}
    </div>
  );
}

// ── ThinkingBlock ───────────────────────────────────────────────────────

/**
 * The model's reasoning, folded: a 22-tall header (chevron, then "Thinking…" while it streams, the
 * summary, or "Thought") in italic secondary callout; open, the text beside a 2 pt separator bar.
 * Mirrors `ThinkingBlock`.
 */
export function ThinkingBlock({
  text,
  streaming = false,
  summary,
  expanded = false,
  state,
  className,
  style,
}: Common & { text?: string; streaming?: boolean; summary?: string; expanded?: boolean }) {
  return (
    <div className={cx("mg-thinking", className)} data-state={state} data-expanded={expanded ? "" : undefined} style={style}>
      <div className="mg-thinking__header">
        <Icon name={expanded ? "chevronDown" : "chevronRight"} color="secondaryLabel" className="mg-thinking__chevron" />
        <span>{streaming ? "Thinking…" : summary ?? "Thought"}</span>
      </div>
      {expanded && (text ? <div className="mg-thinking__body">{text}</div> : <div className="mg-thinking__empty">No thinking text was shared.</div>)}
    </div>
  );
}

// ── ToolCallCard ────────────────────────────────────────────────────────

export type ToolCallStatus = "running" | "waiting" | "succeeded" | "failed" | "denied" | "cancelled";

function StatusGlyph({ status }: { status: ToolCallStatus }) {
  switch (status) {
    case "running":
      return <AnimatedIcon glyph="spinner" loop size={12} color="secondaryLabel" />;
    case "waiting":
      return <span className="mg-tool-call__dot" />;
    case "succeeded":
      return <Icon name="checkmark" color="success" />;
    case "failed":
      return <Icon name="xmark" color="destructive" />;
    case "denied":
      return <Icon name="xmark" color="secondaryLabel" />;
    default:
      return <span className="mg-tool-call__dash" />;
  }
}

/**
 * A tool call on a card (radius 6, 0.5 pt border): a 28-tall header with a status glyph, the tool's
 * mono name, a one-line summary, the duration and a chevron; open, the arguments and the result as
 * mono blocks. `footer` and `media` follow the blocks. Mirrors `ToolCallCard`, `ToolCallStatus`.
 */
export function ToolCallCard({
  name,
  summary,
  status,
  duration,
  expanded = false,
  arguments: args,
  result,
  footer,
  media,
  state,
  className,
  style,
}: Common & {
  name: string;
  summary: string;
  status: ToolCallStatus;
  duration?: string;
  expanded?: boolean;
  arguments?: string;
  result?: string;
  footer?: React.ReactNode;
  media?: React.ReactNode;
}) {
  return (
    <div className={cx("mg-tool-call", className)} data-state={state} data-status={status} style={style}>
      <div className="mg-tool-call__header">
        <span className="mg-tool-call__status" aria-label={status}><StatusGlyph status={status} /></span>
        <span className="mg-tool-call__name">{name}</span>
        <span className="mg-tool-call__summary">{summary}</span>
        <span className="mg-tool-call__spacer" />
        {duration && <span className="mg-tool-call__duration">{duration}</span>}
        <Icon name={expanded ? "chevronDown" : "chevronRight"} color="secondaryLabel" />
      </div>
      {expanded && (
        <div className="mg-tool-call__body">
          {args !== undefined && (
            <>
              <div className="mg-tool-call__caption">Arguments</div>
              <pre className="mg-tool-call__block">{args}</pre>
            </>
          )}
          {result !== undefined && (
            <>
              <div className="mg-tool-call__caption">Result</div>
              <pre className="mg-tool-call__block">{result}</pre>
            </>
          )}
          {media}
          {footer}
        </div>
      )}
    </div>
  );
}

// ── PlanChecklist ───────────────────────────────────────────────────────

export type PlanItemStatus = "pending" | "inProgress" | "completed";
export interface PlanItem {
  text: string;
  status: PlanItemStatus;
}

/**
 * An agent's plan on a card: a headline title and "2 of 5" beside it, then a row per step with a
 * glyph (an empty circle, the accent dot, a green check). Mirrors `PlanChecklist`, `PlanItem`.
 */
export function PlanChecklist({
  title = "Plan",
  items,
  state,
  className,
  style,
}: Common & { title?: string; items: PlanItem[] }) {
  const done = items.filter((i) => i.status === "completed").length;
  return (
    <div className={cx("mg-plan", className)} data-state={state} style={style}>
      <div className="mg-plan__header">
        <span className="mg-plan__title">{title}</span>
        <span className="mg-plan__count">{done} of {items.length}</span>
      </div>
      {items.map((item, i) => (
        <div key={i} className="mg-plan__row" data-status={item.status}>
          <span className="mg-plan__glyph">
            {item.status === "completed" ? <Icon name="checkmark" color="success" /> : <span className="mg-plan__mark" />}
          </span>
          <span className="mg-plan__text">{item.text}</span>
        </div>
      ))}
    </div>
  );
}

// ── DiffView ────────────────────────────────────────────────────────────

export type DiffLineKind = "context" | "added" | "removed" | "hunk";
export interface DiffLine {
  kind: DiffLineKind;
  text: string;
  oldLine?: number;
  newLine?: number;
}

/**
 * A file's change on a card: a 28-tall mono title with `actions` trailing, then mono 11.5 lines with
 * old and new line numbers and a +/−/space marker. Added is `success` and removed `destructive` at 14%;
 * a hunk header is on `fill`. Past `maxVisibleLines`, a "Show N more lines" button. Mirrors `DiffView`, `DiffLine`.
 */
export function DiffView({
  title,
  lines,
  maxVisibleLines = 40,
  actions,
  state,
  className,
  style,
}: Common & { title: string; lines: DiffLine[]; maxVisibleLines?: number; actions?: React.ReactNode }) {
  const [all, setAll] = React.useState(false);
  const shown = all ? lines : lines.slice(0, maxVisibleLines);
  const hidden = lines.length - shown.length;
  const marker = (k: DiffLineKind) => (k === "added" ? "+" : k === "removed" ? "−" : " ");
  return (
    <div className={cx("mg-diff", className)} data-state={state} style={style}>
      <div className="mg-diff__header">
        <span className="mg-diff__title">{title}</span>
        {actions && <span className="mg-diff__actions">{actions}</span>}
      </div>
      <div className="mg-diff__lines">
        {shown.map((l, i) => (
          <div key={i} className="mg-diff__line" data-kind={l.kind}>
            {l.kind !== "hunk" && (
              <>
                <span className="mg-diff__num">{l.oldLine ?? ""}</span>
                <span className="mg-diff__num">{l.newLine ?? ""}</span>
                <span className="mg-diff__marker">{marker(l.kind)}</span>
              </>
            )}
            <span className="mg-diff__text">{l.text}</span>
          </div>
        ))}
      </div>
      {hidden > 0 && (
        <div className="mg-diff__more">
          <button type="button" className="mg-diff__more-button" onClick={() => setAll(true)}>
            Show {hidden} more lines
          </button>
        </div>
      )}
    </div>
  );
}

// ── ApprovalCard ────────────────────────────────────────────────────────

export type ApprovalDecision = "allowOnce" | "allowForTurn" | "deny";

const resolvedText: Record<ApprovalDecision, string> = {
  allowOnce: "Allowed",
  allowForTurn: "Allowed for this turn",
  deny: "Denied",
};

/**
 * A request for permission on a card with a 1 pt warning border: a headline, the detail in secondary
 * callout, then Allow (prominent), Allow for This Turn (bordered) and Deny (destructive). Once
 * `resolved`, the buttons give way to the decision. Mirrors `ApprovalCard`, `ApprovalDecision`.
 */
export function ApprovalCard({
  title,
  detail,
  resolved,
  state,
  className,
  style,
}: Common & { title: string; detail: string; resolved?: ApprovalDecision }) {
  return (
    <div className={cx("mg-approval", className)} data-state={state} style={style}>
      <div className="mg-approval__title">{title}</div>
      <div className="mg-approval__detail">{detail}</div>
      {resolved ? (
        <div className="mg-approval__resolved">{resolvedText[resolved]}</div>
      ) : (
        <div className="mg-approval__buttons">
          <Button variant="prominent">Allow</Button>
          <Button variant="bordered">Allow for This Turn</Button>
          <Button variant="bordered" destructive>Deny</Button>
        </div>
      )}
    </div>
  );
}

// ── ChoiceCard ──────────────────────────────────────────────────────────

export interface ChoiceOption {
  label: string;
  description?: string;
}

export interface ChoiceAnswer {
  choices: string[];
  text?: string;
}

export type ChoiceResolution = { answered: ChoiceAnswer } | "cancelled";

function choiceResolvedText(resolution: ChoiceResolution): string {
  if (resolution === "cancelled") return "Cancelled";
  const { choices, text } = resolution.answered;
  const parts = [...choices, ...(text ? [`\u201C${text}\u201D`] : [])];
  return `Answered: ${parts.length ? parts.join(", ") : "nothing"}`;
}

/**
 * A question from an agent with the answers it offers, on a card with a 1 pt accent border (radius 6,
 * padding 10, gap 8): the question in headline, "Choose one" or "Choose any" in tertiary subheadline,
 * the options as `ListRow`s (26 tall, 38 with a description; the picked ones `selected`), an optional
 * Other field, and Submit (prominent, right-aligned, disabled until a choice or text). Once `resolved`,
 * only the question and "Answered: …" or "Cancelled" in secondary callout remain. Mirrors `ChoiceCard`,
 * `ChoiceOption`, `ChoiceAnswer`, `ChoiceResolution`.
 */
export function ChoiceCard({
  question,
  options,
  allowOther = false,
  multiSelect = false,
  selected = [],
  otherText,
  resolved,
  state,
  className,
  style,
}: Common & {
  question: string;
  options: ChoiceOption[];
  allowOther?: boolean;
  multiSelect?: boolean;
  selected?: string[];
  otherText?: string;
  resolved?: ChoiceResolution;
}) {
  const tall = options.some((o) => o.description);
  const canSubmit = selected.length > 0 || !!(allowOther && otherText?.trim());
  return (
    <div className={cx("mg-choice", className)} data-state={state} style={style}>
      <div className="mg-choice__question">{question}</div>
      {resolved ? (
        <div className="mg-choice__resolved">{choiceResolvedText(resolved)}</div>
      ) : (
        <>
          <div className="mg-choice__hint">{multiSelect ? "Choose any" : "Choose one"}</div>
          <div className="mg-choice__options" role="listbox" aria-multiselectable={multiSelect}>
            {options.map((o) => (
              <ListRow
                key={o.label}
                label={o.label}
                subtitle={o.description}
                selected={selected.includes(o.label)}
                height={tall ? 38 : 26}
                margin={0}
              />
            ))}
          </div>
          {allowOther && <TextField placeholder="Other…" value={otherText} label="Other answer" className="mg-choice__other" />}
          <div className="mg-choice__actions">
            <Button variant="prominent" disabled={!canSubmit}>Submit</Button>
          </div>
        </>
      )}
    </div>
  );
}

// ── InlinePrompt ────────────────────────────────────────────────────────

export type InlinePromptPhase = "idle" | "running" | "diff" | "values" | "accepted" | "rejected";

export interface InlineValueRow {
  name: string;
  before: string;
  after: string;
}

/**
 * A small popover for editing in place with an agent, on popover glass (radius 10, padding 8, at most
 * 360 wide): a one-line instruction field and Send; while `running` the field is locked and a spinner,
 * the `status` and Stop show; a `diff` or `values` proposal shows the change over Accept (prominent),
 * Reject (bordered) and Open in Chat (borderless); `accepted` and `rejected` show the answer over the
 * free field. Mirrors `InlinePrompt`, `InlinePromptState`.
 */
export function InlinePrompt({
  phase = "idle",
  placeholder = "Ask Claude to change this…",
  value,
  status,
  diff,
  values,
  state,
  className,
  style,
}: Common & {
  phase?: InlinePromptPhase;
  placeholder?: string;
  value?: string;
  status?: string;
  diff?: { file: string; lines: DiffLine[] };
  values?: { title: string; rows: InlineValueRow[] };
}) {
  const locked = phase === "running" || phase === "diff" || phase === "values";
  const proposal = phase === "diff" || phase === "values";
  return (
    <Popover className={cx("mg-inline-prompt", className)} style={style}>
      <div className="mg-inline-prompt__body" data-state={state}>
        {(phase === "accepted" || phase === "rejected") && (
          <div className="mg-inline-prompt__resolved">{phase === "accepted" ? "Accepted" : "Rejected"}</div>
        )}
        <div className="mg-inline-prompt__field">
          <TextField placeholder={placeholder} value={value} label="Instruction" state={locked ? "disabled" : undefined} />
          {!locked && (
            <Button variant="prominent" disabled={!value}>
              Send
            </Button>
          )}
        </div>
        {phase === "running" && (
          <div className="mg-inline-prompt__status">
            <AnimatedIcon glyph="spinner" loop size={14} color="accent" />
            {status && <span className="mg-inline-prompt__status-text">{status}</span>}
            <Button variant="bordered">Stop</Button>
          </div>
        )}
        {phase === "diff" && diff && <DiffView title={diff.file} lines={diff.lines} maxVisibleLines={12} />}
        {phase === "values" && values && (
          <div className="mg-inline-prompt__values">
            <div className="mg-inline-prompt__values-title">{values.title}</div>
            {values.rows.map((row) => (
              <div key={row.name} className="mg-inline-prompt__value">
                <span className="mg-inline-prompt__value-name">{row.name}</span>
                <span className="mg-inline-prompt__value-before">{row.before}</span>
                <Icon name="chevronRight" color="tertiaryLabel" />
                <span className="mg-inline-prompt__value-after">{row.after}</span>
              </div>
            ))}
          </div>
        )}
        {proposal && (
          <div className="mg-inline-prompt__decision">
            <Button variant="prominent">Accept</Button>
            <Button variant="bordered">Reject</Button>
            <span className="mg-inline-prompt__spacer" />
            <Button variant="borderless">Open in Chat</Button>
          </div>
        )}
      </div>
    </Popover>
  );
}

// ── ChatComposer ────────────────────────────────────────────────────────

/**
 * The message box: a card (radius 10, 0.5 pt border; `targeted` a 1.5 pt accent border) with an optional
 * notice, an attachments row, a 1 to 8 line editor and a 28-tall bar: `accessories` left, Send right
 * (disabled unless `canSend`), with Stop before it while `running`. Mirrors `ChatComposer`.
 */
export function ChatComposer({
  running = false,
  canSend = false,
  notice,
  targeted = false,
  attachments,
  accessories,
  placeholder = "Message",
  value,
  state,
  className,
  style,
}: Common & {
  running?: boolean;
  canSend?: boolean;
  notice?: string;
  targeted?: boolean;
  attachments?: React.ReactNode;
  accessories?: React.ReactNode;
  placeholder?: string;
  value?: string;
}) {
  return (
    <div className={cx("mg-composer", className)} data-state={state} data-targeted={targeted ? "" : undefined} style={style}>
      {notice && <div className="mg-composer__notice">{notice}</div>}
      {attachments && <div className="mg-composer__attachments">{attachments}</div>}
      <div className="mg-composer__editor" data-empty={value ? undefined : ""}>
        {value || placeholder}
      </div>
      <div className="mg-composer__bar">
        <div className="mg-composer__accessories">{accessories}</div>
        {running && <Button variant="bordered">Stop</Button>}
        <Button variant="prominent" disabled={!canSend}>Send</Button>
      </div>
    </div>
  );
}

// ── ReferenceChip ───────────────────────────────────────────────────────

export type ReferenceChipState = "normal" | "hover" | "renamed" | "deleted";

/**
 * A reference to something in the scene or a file: an 18-tall capsule (radius 4) on its hue at 14%
 * (24% on hover) with a 12 px letter tile and the label. `deleted` strikes it; `renamed` remembers
 * its `previous` name. `removable` adds a trailing ✕. Mirrors `ReferenceChip`, `ReferenceChipState`.
 */
export function ReferenceChip({
  letter,
  hue: h,
  label,
  state = "normal",
  previous,
  note,
  removable = false,
  className,
  style,
}: {
  letter: string;
  hue: string;
  label: string;
  state?: ReferenceChipState;
  previous?: string;
  note?: string;
  removable?: boolean;
  className?: string;
  style?: React.CSSProperties;
}) {
  const title = state === "deleted" ? note : state === "renamed" && previous ? `Was “${previous}”` : undefined;
  return (
    <span
      className={cx("mg-reference-chip", className)}
      data-state={state}
      title={title}
      style={{ "--chip-hue": hue(h), ...style } as React.CSSProperties}
    >
      <span className="mg-reference-chip__tile" aria-hidden="true">{letter}</span>
      <span className="mg-reference-chip__label">{label}</span>
      {removable && <span className="mg-reference-chip__remove" aria-label="Remove">✕</span>}
    </span>
  );
}

// ── MentionPopup ────────────────────────────────────────────────────────

export interface MentionItem {
  id: string;
  group: string;
  letter: string;
  hue: string;
  label: string;
  detail?: string;
}

/**
 * The @-mention picker on popover glass (radius 10, 300 wide, at most 260 tall, scrolling): items under
 * caption group headers, each a `ListRow` with a `KindBadge`; `selectedId` is prominent. Empty reads
 * "No matches". Mirrors `MentionPopup`, `MentionItem`.
 */
export function MentionPopup({
  items,
  selectedId,
  className,
  style,
}: Common & { items: MentionItem[]; selectedId?: string }) {
  const groups: string[] = [];
  for (const it of items) if (!groups.includes(it.group)) groups.push(it.group);
  return (
    <Popover className={cx("mg-mention", className)} style={style}>
      <div className="mg-mention__scroll" role="listbox">
        {items.length === 0 && <div className="mg-mention__empty">No matches</div>}
        {groups.map((g) => (
          <div key={g}>
            <div className="mg-mention__group">{g}</div>
            {items.filter((it) => it.group === g).map((it) => (
              <ListRow key={it.id} label={it.label} detail={it.detail} selected={it.id === selectedId} prominent margin={4}>
                <KindBadge letter={it.letter} hue={it.hue} />
              </ListRow>
            ))}
          </div>
        ))}
      </div>
    </Popover>
  );
}
