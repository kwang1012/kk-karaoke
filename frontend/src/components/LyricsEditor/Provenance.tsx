import { AudioLines, CircleAlert, CircleHelp, Clock, Mic, Sparkles } from 'lucide-react';
import { cn } from 'src/lib/utils';
import { useT, type TranslationKey } from 'src/i18n';
import type { LyricsInfo } from './info';

function Chip({ tone, icon, children }: { tone: 'good' | 'warn' | 'muted'; icon: React.ReactNode; children: React.ReactNode }) {
  return (
    <span
      className={cn(
        'inline-flex items-center gap-1.5 rounded-full border px-2.5 py-0.5 text-xs font-medium [&_svg]:size-3.5',
        tone === 'good' && 'border-emerald-500/30 bg-emerald-500/10 text-emerald-700 dark:text-emerald-400',
        tone === 'warn' && 'border-amber-500/30 bg-amber-500/10 text-amber-700 dark:text-amber-400',
        tone === 'muted' && 'text-muted-foreground'
      )}
    >
      {icon}
      {children}
    </span>
  );
}

const SOURCES = ['ytmusic', 'lrclib', 'netease', 'qq', 'kugou', 'kuwo', 'spicy', 'binimum', 'unison', 'ovh', 'whisper', 'aligned'];

/** Where the lyrics came from and how far to trust them, in a line of chips, with notes below. */
export default function Provenance({ info, dirty, untimedOnly }: { info: LyricsInfo; dirty: boolean; untimedOnly: boolean }) {
  const t = useT();
  const source = info.source && SOURCES.includes(info.source) ? t(`editor.source.${info.source}` as TranslationKey) : info.source ? t('editor.source.unknown') : null;
  const confidence = info.confidence;
  const whisper = info.source === 'whisper';
  // Words kept through an edit are filed as aligned, but they are still the provider's.
  const wordSourceKey = info.wordSource === 'aligned' && info.wordOrigin ? info.wordOrigin : info.wordSource;
  const wordSourceLabel = wordSourceKey && SOURCES.includes(wordSourceKey) ? t(`editor.source.${wordSourceKey}` as TranslationKey) : '';

  return (
    <div className="flex flex-col gap-2">
      <div className="flex flex-wrap items-center gap-2">
        {untimedOnly ? (
          <Chip tone="warn" icon={<Clock />}>{t('editor.confidence.unsynced')}</Chip>
        ) : confidence === 'approximate' || confidence === 'unsynced' ? (
          <Chip tone="warn" icon={<Sparkles />}>{t(`editor.confidence.${confidence}` as TranslationKey)}</Chip>
        ) : !confidence ? (
          <Chip tone="muted" icon={<CircleAlert />}>{t('editor.confidence.none')}</Chip>
        ) : null}
        {source && <Chip tone="muted" icon={whisper ? <Mic /> : <Sparkles />}>{source}</Chip>}
        {info.hasWords && (!info.edited || info.wordSource === 'aligned') && (
          <Chip tone="good" icon={<Sparkles />}>
            {t('editor.words', { source: wordSourceLabel })}
          </Chip>
        )}
        {info.aligned && (
          <Chip tone="good" icon={<AudioLines />}>
            {t('editor.alignedBy', { percent: Math.round((info.aligned.score ?? 0) * 100) })}
          </Chip>
        )}
        {!!info.aligned?.guessed && (
          <Chip tone="warn" icon={<CircleHelp />}>{t('editor.guessedLines', { count: info.aligned.guessed })}</Chip>
        )}
      </div>
      {(whisper || info.notes.length > 0 || (info.hasWords && dirty)) && (
        <ul className="flex flex-col gap-0.5 text-xs text-muted-foreground">
          {whisper && <li>{t('editor.whisperNote')}</li>}
          {info.notes.filter((n) => !n.startsWith('Timed by ') && (!whisper || !n.startsWith('No provider'))).map((n) => <li key={n}>{n}</li>)}
          {info.hasWords && dirty && <li className="text-amber-700 dark:text-amber-400">{t('editor.wordsLost')}</li>}
        </ul>
      )}
    </div>
  );
}
