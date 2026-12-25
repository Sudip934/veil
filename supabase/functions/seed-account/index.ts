import { createClient } from 'npm:@supabase/supabase-js@2.87.3';
import { seedAccountHandler, type SeedAccountBackend, type SeedUser } from './handler.ts';

const url = Deno.env.get('SUPABASE_URL');
const secret = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
let backend: SeedAccountBackend | null = null;
if (url && secret) {
  const options = { auth: { persistSession: false, autoRefreshToken: false } };
  const admin = createClient(url, secret, options);
  const mapped = (user: {
    id: string; email?: string; is_anonymous?: boolean; app_metadata: Record<string, unknown>;
  }): SeedUser => ({
    id: user.id,
    email: user.email || null,
    isAnonymous: user.is_anonymous === true,
    method: typeof user.app_metadata.veil_auth_method === 'string'
      ? user.app_metadata.veil_auth_method : undefined,
  });
  backend = {
    async protocolReady() {
      const { data, error } = await admin.rpc('seed_account_protocol_version');
      return !error && data === 1;
    },
    async create(email, password) {
      const { data, error } = await admin.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        app_metadata: { veil_auth_method: 'phrase' },
      });
      return error || !data.user ? null : mapped(data.user);
    },
  };
}
Deno.serve(seedAccountHandler(backend));
