/**
 * Local CLI: reset a user's password to a user-defined value.
 *
 * Usage:
 *   node scripts/reset-admin.js            # reset the default admin user
 *   node scripts/reset-admin.js <username> # reset a specific user
 *   npm run reset-admin                    # same as the first
 *
 * Behaviour:
 *   - Prompts for a new password (input is echoed so you can see it)
 *   - Enforces a minimum length of 6 characters
 *   - Clears current_token to invalidate all existing sessions
 *   - Resets login_fail_count / lock_until and sets status to offline
 *   - Runs locally only; no HTTP endpoint is exposed
 */
import { fileURLToPath } from 'url';
import path from 'path';
import readline from 'node:readline';
import bcrypt from 'bcryptjs';
import { sequelize, User } from '../src/models/index.js';

const MIN_PASSWORD_LENGTH = 6;
const DEFAULT_USERNAME = 'admin';

/**
 * Reset the given user's password and clear sessions / unlock the account.
 * @param {string} username - target user, defaults to admin
 * @param {string} newPassword - new plaintext password (min length enforced)
 * @returns {Promise<{ok:boolean, message?:string}>}
 */
export async function resetAdminPassword(username = DEFAULT_USERNAME, newPassword) {
  const target = String(username).trim();
  if (!target) {
    return { ok: false, message: 'username is required' };
  }

  const pwd = newPassword == null ? '' : String(newPassword);
  if (pwd.length < MIN_PASSWORD_LENGTH) {
    return { ok: false, message: `password must be at least ${MIN_PASSWORD_LENGTH} characters` };
  }

  const user = await User.findOne({ where: { username: target } });
  if (!user) {
    return { ok: false, message: `user "${target}" does not exist` };
  }

  const hashedPassword = await bcrypt.hash(pwd, 10);

  // Single atomic update; also force all existing sessions offline
  await user.update({
    password: hashedPassword,
    current_token: null,
    login_fail_count: 0,
    lock_until: null,
    status: 'offline'
  });

  return { ok: true };
}

/**
 * Prompt (echoed) for a new password, re-asking until it meets the min length.
 * Resolves null on EOF / Ctrl+C without a valid answer.
 */
function promptPassword(username) {
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
    let answered = false;
    rl.on('close', () => {
      if (!answered) resolve(null);
    });
    const ask = () => {
      rl.question(`Enter new password for "${username}" (min ${MIN_PASSWORD_LENGTH} chars): `, (answer) => {
        if (answer.length >= MIN_PASSWORD_LENGTH) {
          answered = true;
          rl.close();
          resolve(answer);
        } else {
          console.log(`Password too short. At least ${MIN_PASSWORD_LENGTH} characters required.`);
          ask();
        }
      });
    };
    ask();
  });
}

// Detect whether this module is run directly (ESM: compare argv[1] with module path)
const isMainModule =
  process.argv[1] &&
  path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isMainModule) {
  (async () => {
    const username = process.argv[2] || DEFAULT_USERNAME;
    try {
      const newPassword = await promptPassword(username);
      if (newPassword == null) {
        console.error('Error: no password provided, reset cancelled');
        process.exitCode = 1;
        return;
      }
      const result = await resetAdminPassword(username, newPassword);
      if (!result.ok) {
        console.error(`Error: ${result.message}`);
        process.exitCode = 1;
      } else {
        console.log(`Password for "${username}" has been reset.`);
        console.log('Sessions cleared and account unlocked.');
      }
    } catch (err) {
      console.error('Failed to reset password:', err.message);
      process.exitCode = 1;
    } finally {
      try {
        await sequelize.close();
      } catch (_) {
        // closing the connection must not affect an already completed reset
      }
    }
  })();
}
