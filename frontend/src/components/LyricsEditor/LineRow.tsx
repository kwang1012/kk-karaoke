import type { LyricSinger } from 'src/models/spotify';
import { memo, useState } from 'react';
import { CircleHelp, Clock3, CornerDownRight, CornerUpRight, Minus, Play, Plus, TriangleAlert, Trash2 } from 'lucide-react';
import { IconButton } from 'src/components/ui/button';
import { Tooltip } from 'src/components/ui/tooltip';
import { cn } from 'src/lib/utils';
import { useT } from 'src/i18n';
import { formatTime, parseTime, splitWords, type AlignedWord, type Row } from './model';
import type { RowFind } from './search';

export type RowActions = {
  setSinger: (index: number, singer: LyricSinger | null) => void;
  select: (index: number) => void;
  setTime: (index: number, time: number | null) => void;
  setText: (index: number, text: string) => void;
  pasteLines: (index: number, start: number, end: number, text: string) => boolean;
  stamp: (index: number) => void;
  nudge: (index: number, delta: number) => void;
  playFrom: (index: number) => void;
  /** Word `k` starts now (Enter in its box), and the caret moves on to the next word. */
  stampWord: (index: number, k: number) => void;
  insertAbove: (index: number) => void;
  insertBelow: (index: number) => void;
  remove: (index: number) => void;
  focusNext: (index: number) => void;
  setWords: (index: number, words: AlignedWord[]) => void;
  renameWord: (index: number, word: number, text: string) => void;
  now: () => number;
  playAt: (time: number) => void;
  register: (id: number, el: HTMLDivElement | null) => void;
};

type Mark = { from: number; to: number; current: boolean };

/** The text laid over a box with the found stretches tinted, so a match shows where it is inside the word. */
function Marks({ text, marks }: { text: string; marks: Mark[] }) {
  const parts: React.ReactNode[] = [];
  let at = 0;
  [...marks].sort((a, b) => a.from - b.from).forEach((m, i) => {
    if (m.from > at) parts.push(text.slice(at, m.from));
    parts.push(
      <mark key={i} className={cn('rounded-sm text-transparent', m.current ? 'bg-orange-400/70 outline outline-1 outline-orange-500' : 'bg-yellow-300/50')}>
        {text.slice(m.from, m.to)}
      </mark>
    );
    at = m.to;
  });
  parts.push(text.slice(at));
  return (
    <span aria-hidden className="pointer-events-none absolute inset-0 flex items-center overflow-hidden whitespace-pre rounded-md border border-transparent px-1.5 text-base text-transparent">
      <span>{parts}</span>
    </span>
  );
}

const composing = (e: React.KeyboardEvent) => e.nativeEvent.isComposing || e.keyCode === 229;

type Props = { singers: LyricSinger[]; showSinger: boolean; row: Row; index: number; active: boolean; /** the word being sung now, in this row's words */ activeWord?: number; selected: boolean; outOfOrder: boolean; /** where a search found something in this line */ found?: RowFind; actions: RowActions };

/** One word of a line in its own box: Enter or leaving the box applies the edit, Escape drops it. */
function BoxInput({ value, label, wordId, timed, sung, marks, rowId, placeholder, className, onCommit, onPaste, onEnter, onStamp, onFocus }: {
  value: string; label: string; wordId?: string; timed?: boolean; sung?: boolean; /** stretches of the text a search found */ marks?: Mark[]; rowId?: number; placeholder?: string; className?: string;
  onCommit: (text: string) => void; onPaste: (e: React.ClipboardEvent<HTMLInputElement>) => void; onEnter: () => void; onStamp: () => void; onFocus?: () => void;
}) {
  const [draft, setDraft] = useState<string | null>(null);
  const finish = () => {
    if (draft !== null) onCommit(draft);
    setDraft(null);
  };
  const input = (
    <input
      value={draft ?? value}
      placeholder={placeholder}
      spellCheck={false}
      aria-label={label}
      data-row-text={rowId}
      data-word={wordId}
      onFocus={onFocus}
      onChange={(e) => setDraft(e.target.value)}
      onBlur={finish}
      onPaste={onPaste}
      onKeyDown={(e) => {
        if (composing(e)) return;
        if (e.key === 'Escape') setDraft(null);
        if (e.key === 'Enter') {
          e.preventDefault();
          // A word box: Enter first applies a text edit that is still pending, otherwise it times the word.
          const editing = wordId !== undefined && draft !== null && draft.trim() !== value;
          finish();
          if (e.metaKey || e.ctrlKey) onStamp();
          else if (!editing) onEnter();
        }
      }}
      className={cn(
        'h-8 rounded-md border bg-background px-1.5 text-base outline-none [field-sizing:content] min-w-6 focus:border-ring focus:ring-2 focus:ring-ring/30',
        timed ? 'border-primary/50' : 'border-dashed text-muted-foreground',
        sung && 'border-primary bg-primary/20 font-semibold text-primary',
        className
      )}
    />
  );
  // A word's box is always wrapped, so a search starting or ending does not rebuild it (and drop the caret).
  if (wordId === undefined) return input;
  return (
    <span className="relative inline-flex">
      {input}
      {marks && marks.length > 0 && draft === null && <Marks text={value} marks={marks} />}
    </span>
  );
}

/** One lyric line: its time, its words, and what can be done to it. */
function LineRow({ row, index, active, activeWord, selected, outOfOrder, found, actions, singers, showSinger }: Props) {
  const t = useT();
  // While the time is being typed it is text; it becomes a time when the field is left.
  const [draft, setDraft] = useState<string | null>(null);
  const untimed = row.time === null;
  // The line as boxes, one per word. Words that have been timed keep their timing when one is corrected.
  const boxes = row.words?.length
    ? row.words.map((w, k) => ({ text: w.text.trim(), k })).filter((b) => b.text)
    : splitWords(row.text).map((text) => ({ text: text.trim(), k: undefined as number | undefined }));
  const tokens = splitWords(row.text);
  // Where each box's text sits in the line, to tint what a search found inside it.
  let searched = 0;
  const boxAt = boxes.map((b) => {
    const at = row.text.indexOf(b.text, searched);
    if (at >= 0) searched = at + b.text.length;
    return at;
  });
  const marksFor = (n: number): Mark[] | undefined => {
    const at = boxAt[n];
    if (!found || at < 0) return undefined;
    const to = at + boxes[n].text.length;
    return found.ranges.flatMap((r, i) => (r.end > at && r.start < to ? [{ from: Math.max(r.start, at) - at, to: Math.min(r.end, to) - at, current: i === found.current }] : []));
  };

  const editBox = (n: number, text: string) => {
    const box = boxes[n];
    if (!box || !text.trim() || text.trim() === box.text) return;
    if (box.k !== undefined) actions.renameWord(index, box.k, text.trim());
    else {
      const next = [...tokens];
      next[n] = text.trim() + (tokens[n].match(/\s*$/)?.[0] ?? '');
      actions.setText(index, next.join(''));
    }
  };
  const addText = (text: string) => {
    if (!text.trim()) return;
    const space = /[A-Za-z0-9]$/.test(row.text) && /^[A-Za-z0-9]/.test(text) ? ' ' : '';
    actions.setText(index, row.text + space + text.trim());
  };
  /** Multi-line paste goes to the line as a whole; `before` is how much of the line is left of this box. */
  const onPasteIn = (e: React.ClipboardEvent<HTMLInputElement>, before: number) => {
    const el = e.currentTarget;
    const start = before + (el.selectionStart ?? el.value.length);
    const end = before + (el.selectionEnd ?? el.value.length);
    if (actions.pasteLines(index, start, end, e.clipboardData.getData('text'))) e.preventDefault();
  };

  const finishTime = () => {
    if (draft === null) return;
    if (draft.trim() === '') actions.setTime(index, null);
    else {
      const parsed = parseTime(draft);
      if (parsed !== null) actions.setTime(index, parsed);
    }
    setDraft(null);
  };

  const small = (label: string, onClick: () => void, icon: React.ReactNode, tone = '') => (
    <Tooltip title={label} side="top">
      <IconButton size="small" aria-label={label} tabIndex={-1} onClick={onClick} className={cn('text-muted-foreground hover:text-foreground', tone)}>
        {icon}
      </IconButton>
    </Tooltip>
  );

  return (
    <div
      ref={(el) => actions.register(row.id, el)}
      data-row-index={index}
      onMouseDown={(e) => {
        // Clicking anywhere on the row selects it, but keep the caret when the click is in a field.
        if (!(e.target instanceof HTMLInputElement) && !(e.target instanceof HTMLSelectElement)) e.preventDefault();
        actions.select(index);
      }}
      className={cn(
        'group grid grid-cols-[2rem_6.75rem_minmax(0,1fr)_auto] items-center gap-2 rounded-lg border px-2 py-1 transition-colors',
        active ? 'border-primary/40 bg-primary/10' : 'border-transparent hover:bg-accent/60',
        selected && 'ring-1 ring-primary/60'
      )}
    >
      <span className={cn('text-right text-xs tabular-nums', active ? 'font-semibold text-primary' : 'text-muted-foreground')}>
        {index + 1}
      </span>
      <div className="relative">
        <input
          value={draft ?? (row.time === null ? '' : formatTime(row.time))}
          placeholder={t('editor.timePlaceholder')}
          inputMode="decimal"
          spellCheck={false}
          aria-label={t('editor.timePlaceholder')}
          onFocus={() => actions.select(index)}
          onChange={(e) => setDraft(e.target.value)}
          onBlur={finishTime}
          onKeyDown={(e) => {
            if (composing(e)) return;
            if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) {
              e.preventDefault();
              setDraft(null);
              actions.stamp(index);
            } else if (e.key === 'Enter') (e.target as HTMLInputElement).blur();
            if (e.key === 'Escape') setDraft(null);
          }}
          className={cn(
            'h-8 w-full rounded-md border bg-background px-2 text-sm tabular-nums outline-none focus:border-ring focus:ring-2 focus:ring-ring/30',
            untimed && 'border-dashed border-amber-500/70 placeholder:text-amber-600/70',
            (outOfOrder || row.guess) && 'border-amber-500/70'
          )}
        />
        {row.guess && !outOfOrder && (
          <Tooltip title={t('editor.alignGuess')} side="top">
            <CircleHelp className="pointer-events-auto absolute top-1/2 -right-5 size-4 -translate-y-1/2 text-amber-500" aria-label={t('editor.alignGuess')} />
          </Tooltip>
        )}
        {outOfOrder && (
          <Tooltip title={t('editor.outOfOrder')} side="top">
            <TriangleAlert className="pointer-events-auto absolute top-1/2 -right-5 size-4 -translate-y-1/2 text-amber-500" aria-label={t('editor.outOfOrder')} />
          </Tooltip>
        )}
      </div>
      <div className="flex min-w-0 flex-wrap items-center gap-1">
        {boxes.map((b, n) => (
          <BoxInput
            key={n}
            value={b.text}
            label={t('editor.word.text')}
            wordId={`${row.id}:${n}`}
            timed={b.k !== undefined}
            sung={b.k !== undefined && b.k === activeWord}
            marks={marksFor(n)}
            onCommit={(text) => editBox(n, text)}
            onPaste={(e) => onPasteIn(e, tokens.slice(0, n).join('').length)}
            onEnter={() => actions.stampWord(index, n)}
            onStamp={() => actions.stamp(index)}
          />
        ))}
        <BoxInput
          value=""
          label={t('editor.textPlaceholder')}
          rowId={row.id}
          placeholder={boxes.length ? '+' : row.time !== null ? t('editor.instrumental') : t('editor.textPlaceholder')}
          onFocus={() => actions.select(index)}
          onCommit={addText}
          onPaste={(e) => onPasteIn(e, row.text.length)}
          onEnter={() => actions.focusNext(index)}
          onStamp={() => actions.stamp(index)}
          className={boxes.length ? 'min-w-8 border-transparent bg-transparent text-muted-foreground hover:border-border' : 'min-w-40 flex-1'}
        />
      </div>
      {showSinger && <select
        aria-label={t('lyrics.singerPart')}
        className="col-start-3 row-start-2 h-8 w-32 max-w-full min-w-0 rounded-md border bg-background px-1 text-xs"
        value={row.singer?.id || ''}
        onChange={(e) => {
          const id = e.target.value;
          const defaults: LyricSinger[] = [
            { id: 'manual-1', kind: 'person', slot: 1 },
            { id: 'manual-2', kind: 'person', slot: 2 },
            { id: 'manual-together', kind: 'group', slot: 0 },
          ];
          actions.setSinger(index, [...singers, ...defaults].find((s) => s.id === id) || null);
        }}
      >
        <option value="">{t('lyrics.unassigned')}</option>
        {singers.map((s) => <option key={s.id} value={s.id}>{s.name || (s.kind === 'group' ? t('lyrics.together') : t('lyrics.singer', { number: s.slot }))}</option>)}
        {![1, 2].every((slot) => singers.some((s) => s.kind === 'person' && s.slot === slot)) && [1, 2].filter((slot) => !singers.some((s) => s.kind === 'person' && s.slot === slot)).map((slot) =>
          <option key={`manual-${slot}`} value={`manual-${slot}`}>{t('lyrics.singer', { number: slot })}</option>)}
        {!singers.some((s) => s.kind === 'group') && <option value="manual-together">{t('lyrics.together')}</option>}
      </select>}
      <div className={cn('col-start-4 row-start-1 flex items-center opacity-0 transition-opacity group-hover:opacity-100 group-focus-within:opacity-100', selected && 'opacity-100')}>
        {small(t('editor.stampNow'), () => actions.stamp(index), <Clock3 className="size-4" />, 'text-primary hover:text-primary')}
        {small(t('editor.playFromHere'), () => actions.playFrom(index), <Play className="size-4" />)}
        {small(t('editor.earlier'), () => actions.nudge(index, -0.1), <Minus className="size-4" />)}
        {small(t('editor.later'), () => actions.nudge(index, 0.1), <Plus className="size-4" />)}
        {small(t('editor.insertAbove'), () => actions.insertAbove(index), <CornerUpRight className="size-4" />)}
        {small(t('editor.insertBelow'), () => actions.insertBelow(index), <CornerDownRight className="size-4" />)}
        {small(t('editor.deleteLine'), () => actions.remove(index), <Trash2 className="size-4" />, 'hover:text-destructive')}
      </div>
    </div>
  );
}

export default memo(LineRow);
