import React from 'react';
import { Wrench, RefreshCw, ShieldCheck } from 'lucide-react';

export const MAINTENANCE_TITLE = 'Sistema em manutenção';
export const MAINTENANCE_BODY =
  'Estamos realizando uma atualização programada para melhorar a plataforma. O acesso está temporariamente suspenso e será restabelecido assim que concluirmos a manutenção.';

/**
 * MaintenancePage — tela exibida durante a janela de manutenção (Issue #156).
 *
 * Não exibe dados de igreja, UUIDs, tokens ou detalhes técnicos.
 * Oferece ação de recarregar e acesso discreto apenas para autenticação de verificação (Janela B).
 */
export default function MaintenancePage({
  onRetry,
  onOpenVerificationLogin,
  showUnauthorizedNotice = false,
  onSignOut,
}) {
  const handleRetry = () => {
    if (typeof onRetry === 'function') {
      onRetry();
      return;
    }
    if (typeof window !== 'undefined' && window.location) {
      window.location.reload();
    }
  };

  return (
    <div className="login-page" role="main" aria-labelledby="maintenance-title">
      <div className="login-card" style={{ maxWidth: '480px', textAlign: 'center' }}>
        <div
          style={{
            width: '56px',
            height: '56px',
            margin: '0 auto 16px',
            borderRadius: '14px',
            background: 'var(--primary-surface)',
            border: '1px solid var(--primary-border)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            color: 'var(--primary)',
          }}
          aria-hidden="true"
        >
          <Wrench size={26} />
        </div>

        <h1
          id="maintenance-title"
          style={{ fontSize: '22px', fontWeight: 800, color: 'var(--text-primary)', marginBottom: '12px' }}
        >
          {MAINTENANCE_TITLE}
        </h1>

        <p style={{ fontSize: '14px', lineHeight: 1.6, color: 'var(--text-secondary)', marginBottom: '20px' }}>
          {MAINTENANCE_BODY}
        </p>

        {showUnauthorizedNotice && (
          <p
            role="status"
            style={{
              fontSize: '12px',
              color: 'var(--text-muted)',
              marginBottom: '16px',
              padding: '8px 12px',
              background: 'var(--bg-surface)',
              border: '1px solid var(--border-subtle)',
              borderRadius: 'var(--radius-md)',
            }}
          >
            Esta conta não possui liberação para acesso durante a manutenção.
          </p>
        )}

        <div style={{ display: 'flex', flexDirection: 'column', gap: '10px', alignItems: 'center' }}>
          <button
            type="button"
            className="btn-primary"
            onClick={handleRetry}
            style={{ width: '100%', justifyContent: 'center' }}
          >
            <RefreshCw size={16} />
            <span>Tentar novamente</span>
          </button>

          {typeof onSignOut === 'function' && (
            <button
              type="button"
              onClick={onSignOut}
              style={{
                background: 'transparent',
                border: 'none',
                color: 'var(--text-muted)',
                fontSize: '12px',
                cursor: 'pointer',
                padding: '4px 8px',
              }}
            >
              Sair da conta atual
            </button>
          )}
        </div>

        {typeof onOpenVerificationLogin === 'function' && (
          <div
            style={{
              marginTop: '24px',
              paddingTop: '14px',
              borderTop: '1px solid var(--border-subtle)',
            }}
          >
            <button
              type="button"
              onClick={onOpenVerificationLogin}
              style={{
                display: 'inline-flex',
                alignItems: 'center',
                gap: '6px',
                background: 'transparent',
                border: 'none',
                color: 'var(--text-muted)',
                fontSize: '12px',
                cursor: 'pointer',
                textDecoration: 'underline',
              }}
            >
              <ShieldCheck size={13} />
              <span>Acesso para verificação</span>
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
