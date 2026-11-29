import { useEffect, useRef, useState, type RefObject } from 'react';
import {
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  View,
  useColorScheme,
  type TextInputInstance,
} from 'react-native';
import Animated, { FadeIn, FadeOut, ZoomIn } from 'react-native-reanimated';
import type { AccountController } from '../core/useAccount';
import { notify } from '../platform/haptics';
import { SFSymbol } from './SFSymbol';

/**
 * Sign in with an email code, drawn in Omiro's sign-in style: a lavender page, a speech bubble
 * above the form, a glass pill for the email with a round send button, and six boxes for the code.
 * The native account does the work; this only shows it and passes taps along.
 */

const CODE_LENGTH = 6;
const BAR_HEIGHT = 68;
const SEND_SIZE = 52;
const PEBBLE_GAP = 6;

const light = {
  background: '#F4F2FB',
  card: '#FFFFFF',
  foreground: '#14121F',
  muted: '#6B6880',
  primary: '#6C4DFF',
  primaryText: '#FFFFFF',
  barControl: 'rgba(127, 127, 160, 0.3)',
  border: 'rgba(20, 18, 31, 0.12)',
  destructive: '#D93B5B',
  placeholder: 'rgba(20, 18, 31, 0.45)',
};

const dark: typeof light = {
  background: '#0B0A14',
  card: '#1B1830',
  foreground: '#F4F2FF',
  muted: '#A6A2BE',
  primary: '#6C4DFF',
  primaryText: '#FFFFFF',
  barControl: 'rgba(127, 127, 160, 0.3)',
  border: 'rgba(244, 242, 255, 0.14)',
  destructive: '#FF7A93',
  placeholder: 'rgba(244, 242, 255, 0.45)',
};

function useOmiroColors() {
  return useColorScheme() === 'dark' ? dark : light;
}

/** The speech bubble: a rounded card with a little tail pointing up at the brand mark. */
function Bubble({ text, color }: { text: string; color: typeof light }) {
  return (
    <Animated.View
      key={text}
      accessibilityLiveRegion="polite"
      entering={ZoomIn.springify().damping(14)}
      exiting={FadeOut.duration(120)}
      style={[styles.bubble, { backgroundColor: color.card }]}
    >
      <View style={[styles.tail, { backgroundColor: color.card }]} />
      <Text style={[styles.bubbleText, { color: color.foreground }]}>{text}</Text>
    </Animated.View>
  );
}

/** The six code boxes. One hidden TextInput does the typing; the boxes only show it. */
function CodeBoxes({
  value,
  onChangeText,
  editable,
  hasError,
  color,
  inputRef,
}: {
  value: string;
  onChangeText: (text: string) => void;
  editable: boolean;
  hasError: boolean;
  color: typeof light;
  inputRef: RefObject<TextInputInstance | null>;
}) {
  const digits = value.padEnd(CODE_LENGTH, ' ').slice(0, CODE_LENGTH).split('');
  const active = Math.min(value.length, CODE_LENGTH - 1);
  return (
    <Pressable onPress={() => inputRef.current?.focus()} style={styles.codeRow}>
      {digits.map((digit, index) => {
        const isActive = editable && index === active;
        return (
          <View
            key={index}
            style={[
              styles.pebble,
              {
                borderColor: hasError ? color.destructive : isActive ? color.primary : color.border,
                backgroundColor: color.card,
              },
            ]}
          >
            <Text style={[styles.digit, { color: color.foreground }]}>{digit.trim()}</Text>
          </View>
        );
      })}
      <TextInput
        ref={inputRef}
        accessibilityLabel="Sign-in code"
        autoComplete="sms-otp"
        autoFocus
        editable={editable}
        keyboardType="number-pad"
        maxLength={CODE_LENGTH}
        onChangeText={onChangeText}
        style={styles.hiddenInput}
        textContentType="oneTimeCode"
        value={value}
      />
    </Pressable>
  );
}

/** Sign in with an email code. The native account does the work; this only shows it and passes taps along. */
export function SignIn({ account }: { account: AccountController }) {
  const color = useOmiroColors();
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const emailRef = useRef<TextInputInstance>(null);
  const codeRef = useRef<TextInputInstance>(null);

  useEffect(() => {
    if (account.step === 'idle') emailRef.current?.focus();
  }, [account.step]);

  const problem = account.problem ? (
    <Text
      accessibilityLiveRegion="polite"
      style={[
        styles.problem,
        { color: account.problemCalm ? color.muted : color.destructive },
      ]}
    >
      {account.problem}
    </Text>
  ) : null;

  const brand = (
    <View style={[styles.brand, { backgroundColor: color.primary }]}>
      <Text style={styles.brandLetter}>s</Text>
    </View>
  );

  if (account.step === 'codeSent') {
    return (
      <View style={[styles.page, { backgroundColor: color.background }]}>
        {brand}
        <Bubble color={color} text={`A code is on its way to ${account.pendingEmail ?? 'you'}.`} />
        <Animated.View entering={FadeIn.delay(120).duration(300)} style={styles.form}>
          <CodeBoxes
            color={color}
            editable={!account.busy}
            hasError={Boolean(account.problem) && !account.problemCalm}
            inputRef={codeRef}
            onChangeText={(text) => {
              const digits = text.replace(/\D/g, '');
              setCode(digits);
              if (account.problem) void account.clearProblem();
            }}
            value={code}
          />
          {problem}
          <Pressable
            accessibilityRole="button"
            disabled={account.busy}
            onPress={() => {
              void notify('success');
              void account.verify(code);
            }}
            style={({ pressed }) => [
              styles.primary,
              {
                backgroundColor: color.primary,
                opacity: account.busy ? 0.5 : pressed ? 0.85 : 1,
              },
            ]}
          >
            <Text style={[styles.primaryText, { color: color.primaryText }]}>
              {account.busy ? 'Checking…' : 'Sign in'}
            </Text>
          </Pressable>
          <Pressable
            accessibilityRole="button"
            disabled={account.busy}
            onPress={() => {
              setCode('');
              void account.cancelSignIn();
            }}
            style={styles.link}
          >
            <Text style={[styles.linkText, { color: color.primary }]}>Use a different email</Text>
          </Pressable>
        </Animated.View>
      </View>
    );
  }

  const canSend = !account.busy && email.trim().length > 0;

  return (
    <View style={[styles.page, { backgroundColor: color.background }]}>
      {brand}
      <Bubble color={color} text="Sign in with your email to see your things." />
      <View style={styles.form}>
        <View
          style={[
            styles.bar,
            {
              backgroundColor: color.card,
              borderColor: problem && !account.problemCalm ? color.destructive : color.border,
            },
          ]}
        >
          <TextInput
            ref={emailRef}
            accessibilityLabel="Email address"
            autoCapitalize="none"
            autoComplete="email"
            autoCorrect={false}
            editable={!account.busy}
            keyboardType="email-address"
            onChangeText={(text) => {
              setEmail(text);
              if (account.problem) void account.clearProblem();
            }}
            onSubmitEditing={() => void account.requestCode(email)}
            placeholder="you@example.com"
            placeholderTextColor={color.placeholder}
            returnKeyType="send"
            style={[styles.input, { color: color.foreground }]}
            textContentType="emailAddress"
            value={email}
          />
          <Pressable
            accessibilityRole="button"
            accessibilityLabel={account.busy ? 'Sending code' : 'Send a code'}
            disabled={!canSend}
            onPress={() => void account.requestCode(email)}
            style={[
              styles.send,
              { backgroundColor: canSend ? color.primary : color.barControl },
            ]}
          >
            <SFSymbol name="arrow.up" size={22} color={color.primaryText} />
          </Pressable>
        </View>
        {problem}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  page: { flex: 1, justifyContent: 'center', paddingHorizontal: 28, gap: 20 },
  brand: {
    width: 64,
    height: 64,
    borderRadius: 20,
    alignItems: 'center',
    justifyContent: 'center',
    alignSelf: 'center',
  },
  brandLetter: { color: '#fff', fontSize: 34, fontWeight: '700' },
  bubble: {
    alignSelf: 'center',
    maxWidth: '100%',
    paddingHorizontal: 16,
    paddingVertical: 10,
    borderRadius: 16,
    shadowColor: '#14121F',
    shadowOpacity: 0.18,
    shadowRadius: 14,
    shadowOffset: { width: 0, height: 6 },
    elevation: 4,
  },
  tail: {
    position: 'absolute',
    top: -5,
    alignSelf: 'center',
    width: 12,
    height: 12,
    borderRadius: 3,
    transform: [{ rotate: '45deg' }],
  },
  bubbleText: { fontSize: 15, fontWeight: '500', textAlign: 'center' },
  form: { width: '100%', maxWidth: 420, alignSelf: 'center', gap: 12 },
  bar: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    height: BAR_HEIGHT,
    paddingStart: 24,
    paddingEnd: 8,
    borderRadius: BAR_HEIGHT / 2,
    borderWidth: 1,
  },
  input: { flex: 1, padding: 0, fontSize: 18 },
  send: {
    width: SEND_SIZE,
    height: SEND_SIZE,
    borderRadius: SEND_SIZE / 2,
    alignItems: 'center',
    justifyContent: 'center',
  },
  codeRow: { flexDirection: 'row', gap: PEBBLE_GAP, alignSelf: 'center' },
  pebble: {
    width: 44,
    height: 52,
    borderRadius: 14,
    borderWidth: 1,
    alignItems: 'center',
    justifyContent: 'center',
  },
  digit: { fontSize: 21, fontWeight: '600', fontVariant: ['tabular-nums'] },
  hiddenInput: { position: 'absolute', opacity: 0, width: 1, height: 1 },
  problem: { fontSize: 13, textAlign: 'center', minHeight: 20 },
  primary: {
    height: 56,
    borderRadius: 28,
    alignItems: 'center',
    justifyContent: 'center',
  },
  primaryText: { fontSize: 17, fontWeight: '600' },
  link: { alignSelf: 'center', padding: 8 },
  linkText: { fontSize: 15, fontWeight: '600' },
});
