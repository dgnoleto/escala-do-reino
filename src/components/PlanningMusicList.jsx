import React, { useEffect, useRef, useState } from 'react';
import { GripVertical, Trash2 } from 'lucide-react';

const moveItem = (list, from, to) => {
  const next = [...list];
  next.splice(to, 0, ...next.splice(from, 1));
  return next;
};

/**
 * Músicas de uma etapa no planejamento: excluir e mudar a ordem (Issue #217).
 * onSave recebe a lista inteira e devolve { success, error }. Sem canEdit, a lista é só leitura.
 */
export default function PlanningMusicList({ musics, canEdit, onSave }) {
  const [drag, setDrag] = useState(null); // { id, from, to, startY, dy }
  const [confirmId, setConfirmId] = useState(null);
  const [pending, setPending] = useState(null); // ordem mostrada enquanto o servidor não responde
  const [error, setError] = useState('');
  const [announcement, setAnnouncement] = useState('');
  const rowsRef = useRef({});
  const handlesRef = useRef({});
  const refocusRef = useRef(null);
  const busy = Boolean(pending);
  const shown = pending || musics;
  const canMove = canEdit && musics.length > 1;

  // Mover a linha na página tira o foco da alça: devolver, para continuar pelo teclado
  useEffect(() => {
    if (refocusRef.current) handlesRef.current[refocusRef.current]?.focus();
  }, [shown]);

  const save = async (next, doneMessage) => {
    setPending(next);
    setError('');
    let res;
    try {
      res = await onSave(next);
    } catch (err) {
      res = { success: false, error: err.message };
    }
    setPending(null);
    if (res?.success) setAnnouncement(doneMessage);
    else setError(res?.error || 'Não foi possível gravar as músicas.');
  };

  const move = (from, to) => {
    if (busy || !canMove || from === to || to < 0 || to >= musics.length) return;
    save(moveItem(musics, from, to), `${musics[from].name}: posição ${to + 1} de ${musics.length}.`);
  };

  const startDrag = (e, id, index) => {
    if (busy || (e.pointerType === 'mouse' && e.button !== 0)) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    refocusRef.current = null;
    setConfirmId(null);
    setDrag({ id, from: index, to: index, startY: e.clientY, dy: 0 });
  };

  const continueDrag = (e) => {
    if (!drag) return;
    // Posição de destino: quantas das outras músicas têm o meio acima do ponteiro
    const to = musics.filter(m => {
      if (m.id === drag.id) return false;
      const rect = rowsRef.current[m.id].getBoundingClientRect();
      return rect.top + rect.height / 2 < e.clientY;
    }).length;
    setDrag({ ...drag, to, dy: e.clientY - drag.startY });
  };

  const endDrag = () => {
    if (!drag) return;
    setDrag(null);
    // A lista pode ter sido recarregada durante o arraste
    if (musics[drag.from]?.id === drag.id) move(drag.from, drag.to);
  };

  const handleKeyDown = (e, id, index) => {
    if (e.key === 'Escape' && drag) {
      setDrag(null);
      return;
    }
    const step = { ArrowUp: -1, ArrowDown: 1 }[e.key];
    if (!step) return;
    e.preventDefault();
    refocusRef.current = id;
    move(index, index + step);
  };

  const remove = (music) => {
    if (busy) return;
    setConfirmId(null);
    refocusRef.current = null;
    save(musics.filter(m => m.id !== music.id), `${music.name}: música excluída.`);
  };

  const dropClass = (index) => {
    if (!drag || drag.to === drag.from || index !== drag.to) return '';
    return drag.to < drag.from ? ' drop-before' : ' drop-after';
  };

  return (
    <div aria-busy={busy}>
      <div className="mini-music-chips">
        {shown.map((m, index) => (
          <div
            key={m.id}
            data-music-id={m.id}
            ref={el => { rowsRef.current[m.id] = el; }}
            className={`planning-music-chip${drag?.id === m.id ? ' dragging' : ''}${dropClass(index)}`}
            style={drag?.id === m.id ? { transform: `translateY(${drag.dy}px)` } : undefined}
          >
            {canMove && (
              <button
                type="button"
                ref={el => { handlesRef.current[m.id] = el; }}
                className="music-icon-btn music-drag-handle"
                aria-label={`Mudar a ordem de ${m.name}, posição ${index + 1} de ${shown.length}. Arraste ou use as setas para cima e para baixo.`}
                title="Arraste para mudar a ordem"
                aria-disabled={busy}
                onPointerDown={e => startDrag(e, m.id, index)}
                onPointerMove={continueDrag}
                onPointerUp={endDrag}
                onPointerCancel={() => setDrag(null)}
                onBlur={() => { refocusRef.current = null; }}
                onKeyDown={e => handleKeyDown(e, m.id, index)}
              >
                <GripVertical size={16} />
              </button>
            )}
            <div className="planning-music-info">
              <strong>{m.name}</strong>{m.key && ` • Tom ${m.key}`}{m.artist && ` (${m.artist})`}
              {m.notes && <div className="planning-music-notes">{m.notes}</div>}
            </div>
            {m.youtubeUrl && (
              <a href={m.youtubeUrl} target="_blank" rel="noreferrer" className="chip-link">
                YouTube ↗
              </a>
            )}
            {canEdit && (
              <button
                type="button"
                className="music-icon-btn music-delete-btn"
                aria-label={`Excluir ${m.name}`}
                title="Excluir música"
                disabled={busy}
                onClick={() => setConfirmId(m.id)}
              >
                <Trash2 size={15} />
              </button>
            )}
            {canEdit && !busy && confirmId === m.id && (
              <div className="music-confirm" role="alertdialog" aria-label={`Excluir a música ${m.name}?`}>
                <span>Excluir a música <strong>{m.name}</strong>?</span>
                <div className="music-confirm-actions">
                  <button type="button" className="btn btn-sm btn-secondary" autoFocus onClick={() => setConfirmId(null)}>
                    Cancelar
                  </button>
                  <button type="button" className="btn btn-sm btn-danger" onClick={() => remove(m)}>
                    Excluir
                  </button>
                </div>
              </div>
            )}
          </div>
        ))}
      </div>
      {busy && <div className="no-music-hint">Gravando...</div>}
      {error && <div className="music-list-error" role="alert">{error}</div>}
      <div className="music-announcement" aria-live="polite">{announcement}</div>
    </div>
  );
}
