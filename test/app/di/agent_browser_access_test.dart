import 'package:aetherlink_browser/aetherlink_browser.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/app/di/agent_browser_access.dart';

void main() {
  const agent = SessionOwnership.agent;
  const delegated = SessionOwnership.delegatedToUser;
  const user = SessionOwnership.user;

  group('shouldResumeAgent', () {
    test('hand-back after the agent asked for help always resumes', () {
      expect(
        shouldResumeAgent(delegated, agent, claimedWhileRunning: false),
        isTrue,
      );
    });

    test('user takeover resumes only if the agent was running', () {
      expect(shouldResumeAgent(user, agent, claimedWhileRunning: true), isTrue);
      expect(
        shouldResumeAgent(user, agent, claimedWhileRunning: false),
        isFalse,
      );
    });

    test('moving control away from the agent never resumes', () {
      expect(
        shouldResumeAgent(agent, user, claimedWhileRunning: true),
        isFalse,
      );
      expect(
        shouldResumeAgent(agent, delegated, claimedWhileRunning: true),
        isFalse,
      );
      expect(
        shouldResumeAgent(agent, agent, claimedWhileRunning: true),
        isFalse,
      );
    });
  });

  test('resume message names the tab and the session to take over', () {
    final text = agentBrowserResumeMessage('GitHub 登录', 'main');
    expect(text, contains('「GitHub 登录」'));
    expect(text, contains('browser_take_over'));
    expect(text, contains('「main」'));
  });
}
