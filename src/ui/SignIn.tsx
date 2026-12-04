import { SignInScreen, type OtpStatus } from '@ponti-studios/ui/native';
import { useState } from 'react';
import type { AccountController } from '../core/useAccount';
import { notify } from '../platform/haptics';

/** A code can only be sent to something that looks like an address; the kit's hint says what is missing. */
const looksLikeEmail = (value: string) => /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(value);

export function SignIn({ account }: { account: AccountController }) {
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const onCodeStep = account.step === 'codeSent';
  const otpStatus: OtpStatus = account.busy
    ? 'checking'
    : account.problem && !account.problemCalm
      ? 'error'
      : 'idle';

  return (
    <SignInScreen
      step={onCodeStep ? 'code' : 'email'}
      email={onCodeStep ? (account.pendingEmail ?? email) : email}
      code={code}
      busy={account.busy}
      problem={account.problem}
      emailValid={looksLikeEmail(email)}
      otpStatus={otpStatus}
      onEmailChange={(value) => {
        setEmail(value);
        if (account.problem) void account.clearProblem();
      }}
      onCodeChange={(value) => {
        setCode(value);
        if (account.problem) void account.clearProblem();
      }}
      onSendCode={() => void account.requestCode(email)}
      onVerify={() => {
        void notify('success');
        void account.verify(code);
      }}
      onChangeEmail={() => {
        setCode('');
        void account.cancelSignIn();
      }}
    />
  );
}
