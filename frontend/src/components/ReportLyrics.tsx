import { useEffect, useState } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { Check, Flag } from 'lucide-react';
import { Button, IconButton } from 'src/components/ui/button';
import { Tooltip } from 'src/components/ui/tooltip';
import { usePlayer } from 'src/store/player';
import { api } from 'src/utils/api';
import { useT } from 'src/i18n';

/** One press tells the admins this song's lyrics look wrong; the song is all they get, so there is nothing to fill in. */
export default function ReportLyrics({ labeled = false }: { labeled?: boolean }) {
  const t = useT();
  const client = useQueryClient();
  const { currentTrack, progress } = usePlayer();
  const id = currentTrack?.id;
  const [sent, setSent] = useState(false);
  useEffect(() => setSent(false), [id]);
  // The thanks goes away after a moment: another spot in the song can be reported too.
  useEffect(() => {
    if (!sent) return;
    const timer = setTimeout(() => setSent(false), 4000);
    return () => clearTimeout(timer);
  }, [sent]);
  if (!id) return null;
  const label = sent ? t('lyrics.reported') : t('lyrics.report');
  const send = () => {
    setSent(true);
    // where in the song they are, so whoever fixes the lyrics knows where to listen
    api.post(`lyrics/${id}/report`, progress > 0 ? { position: Math.round(progress * 10) / 10 } : undefined)
      .then(() => client.invalidateQueries({ queryKey: ['lyrics-reports'] }))
      .catch(() => setSent(false));
  };
  const icon = sent ? <Check className="size-4" /> : <Flag className="size-4" />;
  if (labeled) {
    return (
      <Button variant="outline" className="h-11 w-full justify-center gap-2 rounded-xl" disabled={sent} onClick={send}>
        {icon}
        {label}
      </Button>
    );
  }
  return (
    <Tooltip title={label} side="top">
      <IconButton size="small" aria-label={label} disabled={sent} className="ml-1 hover:bg-white/15" onClick={send}>
        {icon}
      </IconButton>
    </Tooltip>
  );
}
