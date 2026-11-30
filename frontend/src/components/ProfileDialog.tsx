import { useEffect, useState } from 'react';
import AvatarPicker from 'src/components/AvatarPicker';
import { Button } from 'src/components/ui/button';
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from 'src/components/ui/dialog';
import { Input } from 'src/components/ui/input';
import { useT } from 'src/i18n';
import { cn } from 'src/lib/utils';
import { hasRoomProfile, profileIn } from 'src/profile';
import { useActiveRoomId, useRoomStore } from 'src/store/room';
import { PRESET_AVATARS } from 'src/utils';

/**
 * The name and face others see. In a room you can set them for that room only, so a party can know you
 * by another name; "Everywhere" is your main profile (your account's, when signed in).
 */
export default function ProfileDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (open: boolean) => void }) {
  const t = useT();
  const roomId = useActiveRoomId();
  const inRoom = roomId !== 'default';
  const nickname = useRoomStore((state) => state.nickname);
  const avatar = useRoomStore((state) => state.avatar);
  const roomProfiles = useRoomStore((state) => state.roomProfiles);
  const setNickname = useRoomStore((state) => state.setNickname);
  const setAvatar = useRoomStore((state) => state.setAvatar);
  const setRoomProfile = useRoomStore((state) => state.setRoomProfile);
  const roomHasOwn = hasRoomProfile(roomProfiles, roomId);
  const [scope, setScope] = useState<'everywhere' | 'room'>('everywhere');
  const [name, setName] = useState(nickname || '');
  const [face, setFace] = useState<string | null>(avatar || PRESET_AVATARS[0]);

  // what the fields start from: this room's own profile when editing it, else the main one
  const fill = (to: 'everywhere' | 'room') => {
    const shown = to === 'room' ? profileIn({ nickname, avatar }, roomProfiles, roomId) : { nickname, avatar };
    setName(shown.nickname || '');
    setFace(shown.avatar || PRESET_AVATARS[0]);
  };
  useEffect(() => {
    if (!open) return;
    const to = inRoom && roomHasOwn ? 'room' : 'everywhere';
    setScope(to);
    fill(to);
  }, [open]);
  const choose = (to: 'everywhere' | 'room') => {
    setScope(to);
    fill(to);
  };

  const save = () => {
    if (!name.trim()) return;
    if (scope === 'room' && inRoom) setRoomProfile(roomId, { nickname: name.trim(), avatar: face ?? undefined });
    else {
      setNickname(name.trim());
      if (face) setAvatar(face);
    }
    onOpenChange(false);
  };
  const useMain = () => {
    setRoomProfile(roomId, null);
    onOpenChange(false);
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-sm">
        <DialogHeader>
          <DialogTitle>{t('remote.profile')}</DialogTitle>
          <DialogDescription>{scope === 'room' ? t('profile.thisRoomHint') : t('profile.everywhereHint')}</DialogDescription>
        </DialogHeader>
        <div className="space-y-4 px-6 pb-6">
          {inRoom && (
            <div role="tablist" className="grid grid-cols-2 gap-1 rounded-lg bg-secondary p-1 text-sm">
              {(['everywhere', 'room'] as const).map((value) => (
                <button
                  key={value}
                  type="button"
                  role="tab"
                  aria-selected={scope === value}
                  onClick={() => choose(value)}
                  className={cn('rounded-md px-2 py-1.5 transition-colors', scope === value ? 'bg-background font-medium shadow-sm' : 'text-muted-foreground')}
                >
                  {value === 'room' ? t('profile.thisRoom') : t('profile.everywhere')}
                </button>
              ))}
            </div>
          )}
          <Input value={name} maxLength={30} aria-label={t('settings.nickname')} placeholder={t('settings.nickname')} onChange={(e) => setName(e.target.value)} />
          <AvatarPicker className="grid grid-cols-6 gap-2" avatars={PRESET_AVATARS} value={face} onChange={setFace} />
          <Button className="w-full" disabled={!name.trim()} onClick={save}>{t('common.save')}</Button>
          {scope === 'room' && roomHasOwn && (
            <Button className="w-full" variant="ghost" onClick={useMain}>{t('profile.useMain')}</Button>
          )}
        </div>
      </DialogContent>
    </Dialog>
  );
}
