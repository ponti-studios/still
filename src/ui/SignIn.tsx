import { useState } from 'react';
import { NativeThemeProvider, SignInScreen, type OtpStatus } from '@ponti-studios/ui/native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import type { AccountController } from '../core/useAccount';
import { notify } from '../platform/haptics';

/**
 * Sign in with an email code. The screen is the studio's shared one from @ponti-studios/ui, so it
 * looks and behaves like every other app's. This only feeds it Still's account and passes taps back.
 */

const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

export function SignIn({ account }: { account: AccountController }) {
  const insets = useSafeAreaInsets();
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');

  const step = account.step === 'codeSent' ? 'code' : 'email';
  const hasError = Boolean(account.problem) && !account.problemCalm;
  const otpStatus: OtpStatus = hasError ? 'error' : account.busy && step === 'code' ? 'checking' : 'idle';

  const verify = (digits: string) => {
    void notify('success');
    void account.verify(digits);
  };

  return (
    <NativeThemeProvider>
      <SignInScreen
        step={step}
        email={step === 'code' ? (account.pendingEmail ?? email) : email}
        code={code}
        onEmailChange={(text) => {
          setEmail(text);
          if (account.problem) void account.clearProblem();
        }}
        onCodeChange={(text) => {
          const digits = text.replace(/\D/g, '').slice(0, 6);
          setCode(digits);
          if (account.problem) void account.clearProblem();
          if (digits.length === 6) verify(digits);
        }}
        onSendCode={() => void account.requestCode(email.trim())}
        onVerify={() => verify(code)}
        onChangeEmail={() => {
          setCode('');
          void account.cancelSignIn();
        }}
        busy={account.busy}
        problem={account.problem}
        emailValid={EMAIL.test(email.trim())}
        otpStatus={otpStatus}
        wordmark="Still"
        topInset={insets.top}
        bottomInset={insets.bottom}
      />
    </NativeThemeProvider>
  );
}
