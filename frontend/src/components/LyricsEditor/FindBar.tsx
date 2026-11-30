import { CaseSensitive, ChevronDown, ChevronRight, ChevronUp, Regex, Replace, ReplaceAll, WholeWord, X } from 'lucide-react';
import type { RefObject } from 'react';
import { IconButton } from 'src/components/ui/button';
import { Tooltip } from 'src/components/ui/tooltip';
import { useT } from 'src/i18n';
import { cn } from 'src/lib/utils';
import type { FindOptions } from './search';

const composing = (e: React.KeyboardEvent) => e.nativeEvent.isComposing || e.keyCode === 229;

/** The keys that open find (Ctrl/⌘ F) or find and replace (Ctrl H, ⌘⇧ H, Ctrl/⌘ Alt F), as an editor would. */
export function findShortcut(e: { metaKey: boolean; ctrlKey: boolean; shiftKey: boolean; altKey: boolean; code: string }): 'find' | 'replace' | null {
  const mod = e.metaKey || e.ctrlKey;
  if (mod && e.code === 'KeyF' && !e.shiftKey) return e.altKey ? 'replace' : 'find';
  if (e.code === 'KeyH' && !e.altKey && ((e.ctrlKey && !e.shiftKey) || (e.metaKey && e.shiftKey))) return 'replace';
  return null;
}

const FIELD = 'h-8 min-w-0 flex-1 rounded-md border bg-background px-2 text-sm outline-none focus:border-ring focus:ring-2 focus:ring-ring/30';

type Props = {
  query: string;
  replacement: string;
  options: FindOptions;
  showReplace: boolean;
  /** How many matches there are, and which one is current (-1 for none). */
  count: number;
  current: number;
  /** Why the pattern is not valid, when it is not. */
  error: string | null;
  findRef: RefObject<HTMLInputElement | null>;
  replaceRef: RefObject<HTMLInputElement | null>;
  onQuery: (query: string) => void;
  onReplacement: (text: string) => void;
  onOptions: (options: FindOptions) => void;
  onToggleReplace: () => void;
  onNext: () => void;
  onPrev: () => void;
  onReplace: () => void;
  onReplaceAll: () => void;
  onClose: () => void;
  /** Find or replace was asked for again while a field here has the focus. */
  onOpen: (replace: boolean) => void;
};

/** Find and replace over the lines, in the manner of an editor's: Enter for the next match, Shift+Enter the one before, Esc to close. */
export default function FindBar(p: Props) {
  const t = useT();
  const toggle = (key: keyof FindOptions, label: string, icon: React.ReactNode) => (
    <Tooltip title={label} side="bottom">
      <IconButton
        size="small"
        aria-label={label}
        aria-pressed={p.options[key]}
        onClick={() => p.onOptions({ ...p.options, [key]: !p.options[key] })}
        className={cn('text-muted-foreground', p.options[key] && 'bg-primary/15 text-primary')}
      >
        {icon}
      </IconButton>
    </Tooltip>
  );
  const button = (label: string, onClick: () => void, icon: React.ReactNode, disabled = false) => (
    <Tooltip title={label} side="bottom">
      <IconButton size="small" aria-label={label} disabled={disabled} onClick={onClick} className="text-muted-foreground">
        {icon}
      </IconButton>
    </Tooltip>
  );
  const status = p.error ? p.error : !p.query ? '' : p.count === 0 ? t('editor.find.none') : t('editor.find.count', { current: p.current + 1, count: p.count });
  const nothing = p.count === 0;

  return (
    <div
      role="search"
      className="flex items-start gap-2 rounded-lg border bg-card p-2 shadow-sm"
      // keys typed here are for these fields: not for the editor's own shortcuts (undo, delete a line, ...)
      onKeyDown={(e) => {
        const asked = findShortcut(e);
        if (asked) {
          e.preventDefault();
          p.onOpen(asked === 'replace');
        }
        if (!((e.metaKey || e.ctrlKey) && e.code === 'KeyS')) e.stopPropagation(); // saving still works from here
        if (composing(e)) return;
        if (e.key === 'Escape') {
          e.preventDefault();
          p.onClose();
        }
      }}
    >
      <Tooltip title={t('editor.find.toggleReplace')} side="bottom">
        <IconButton
          size="small"
          aria-label={t('editor.find.toggleReplace')}
          aria-expanded={p.showReplace}
          onClick={p.onToggleReplace}
          className="mt-0.5 text-muted-foreground"
        >
          {p.showReplace ? <ChevronDown className="size-4" /> : <ChevronRight className="size-4" />}
        </IconButton>
      </Tooltip>
      <div className="flex min-w-0 flex-1 flex-col gap-1.5">
        <div className="flex flex-wrap items-center gap-1">
          <input
            ref={p.findRef}
            value={p.query}
            placeholder={t('editor.find.placeholder')}
            aria-label={t('editor.find.placeholder')}
            aria-invalid={!!p.error}
            spellCheck={false}
            onChange={(e) => p.onQuery(e.target.value)}
            onKeyDown={(e) => {
              if (composing(e) || e.key !== 'Enter') return;
              e.preventDefault();
              if (e.shiftKey) p.onPrev();
              else p.onNext();
            }}
            className={cn(FIELD, 'max-w-72', p.error && 'border-destructive focus:border-destructive')}
          />
          <span role="status" className={cn('min-w-16 px-1 text-xs tabular-nums', p.error || (p.query && nothing) ? 'text-destructive' : 'text-muted-foreground')}>
            {status}
          </span>
          {toggle('caseSensitive', t('editor.find.matchCase'), <CaseSensitive className="size-4" />)}
          {toggle('wholeWord', t('editor.find.wholeWord'), <WholeWord className="size-4" />)}
          {toggle('regex', t('editor.find.regex'), <Regex className="size-4" />)}
          {button(t('editor.find.previous'), p.onPrev, <ChevronUp className="size-4" />, nothing)}
          {button(t('editor.find.next'), p.onNext, <ChevronDown className="size-4" />, nothing)}
        </div>
        {p.showReplace && (
          <div className="flex flex-wrap items-center gap-1">
            <input
              ref={p.replaceRef}
              value={p.replacement}
              placeholder={t('editor.find.replacePlaceholder')}
              aria-label={t('editor.find.replacePlaceholder')}
              spellCheck={false}
              onChange={(e) => p.onReplacement(e.target.value)}
              onKeyDown={(e) => {
                if (composing(e) || e.key !== 'Enter') return;
                e.preventDefault();
                if (e.metaKey || e.ctrlKey || e.altKey) p.onReplaceAll();
                else p.onReplace();
              }}
              className={cn(FIELD, 'max-w-72')}
            />
            {button(t('editor.find.replace'), p.onReplace, <Replace className="size-4" />, nothing)}
            {button(t('editor.find.replaceAll'), p.onReplaceAll, <ReplaceAll className="size-4" />, nothing)}
          </div>
        )}
      </div>
      {button(t('editor.find.close'), p.onClose, <X className="size-4" />)}
    </div>
  );
}
