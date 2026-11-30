import { SignInScreen } from "@ponti-studios/rnkit";
import { useState } from "react";
import type { AccountController } from "../core/useAccount";
import { notify } from "../platform/haptics";

export function SignIn({ account }: { account: AccountController }) {
  const [email, setEmail] = useState("");
  const [code, setCode] = useState("");
  return (
    <SignInScreen
      step={account.step === "codeSent" ? "code" : "email"}
      email={account.step === "codeSent" ? (account.pendingEmail ?? email) : email}
      code={code}
      busy={account.busy}
      problem={account.problem}
      onEmailChange={(value: string) => {
        setEmail(value);
        if (account.problem) void account.clearProblem();
      }}
      onCodeChange={(value: string) => {
        setCode(value);
        if (account.problem) void account.clearProblem();
      }}
      onSendCode={() => void account.requestCode(email)}
      onVerify={() => {
        void notify("success");
        void account.verify(code);
      }}
      onChangeEmail={() => {
        setCode("");
        void account.cancelSignIn();
      }}
    />
  );
}
