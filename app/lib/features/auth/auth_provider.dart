import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/models.dart';
import 'auth_repository.dart';

class AuthState {
  const AuthState({
    this.user,
    this.isInitializing = true,
    this.isSubmitting = false,
    this.errorMessage,
  });

  final AppUser? user;
  final bool isInitializing;
  final bool isSubmitting;
  final String? errorMessage;

  bool get isAuthenticated => user != null;

  AuthState copyWith({
    AppUser? user,
    bool clearUser = false,
    bool? isInitializing,
    bool? isSubmitting,
    String? errorMessage,
    bool clearError = false,
  }) {
    return AuthState(
      user: clearUser ? null : (user ?? this.user),
      isInitializing: isInitializing ?? this.isInitializing,
      isSubmitting: isSubmitting ?? this.isSubmitting,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier(
    this._repo, {
    void Function(AppUser? user)? onAuthChanged,
  })  : _onAuthChanged = onAuthChanged,
        super(const AuthState()) {
    _restore();
  }

  final AuthRepository _repo;
  final void Function(AppUser? user)? _onAuthChanged;

  Future<void> _restore() async {
    try {
      final user = await _repo.restoreSession();
      state = AuthState(user: user, isInitializing: false);
      _onAuthChanged?.call(user);
    } catch (_) {
      state = const AuthState(isInitializing: false);
    }
  }

  Future<bool> login(String email, String password) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final user = await _repo.login(email: email, password: password);
      state = AuthState(user: user, isInitializing: false);
      _onAuthChanged?.call(user);
      return true;
    } on AuthException catch (e) {
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '登录失败：$e',
      );
      return false;
    }
  }

  Future<bool> register(
    String email,
    String password,
    String displayName,
  ) async {
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final user = await _repo.register(
        email: email,
        password: password,
        displayName: displayName,
      );
      state = AuthState(user: user, isInitializing: false);
      _onAuthChanged?.call(user);
      return true;
    } on AuthException catch (e) {
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '注册失败：$e',
      );
      return false;
    }
  }

  Future<void> logout() async {
    await _repo.logout();
    state = const AuthState(isInitializing: false);
    _onAuthChanged?.call(null);
  }

  void clearError() {
    if (state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }
}
