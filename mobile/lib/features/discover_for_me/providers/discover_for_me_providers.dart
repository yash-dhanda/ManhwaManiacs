import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/features/discover_for_me/repositories/discover_for_me_repository.dart';
import 'package:manhwamaniacs/features/discover_for_me/repositories/discover_for_me_repository_impl.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';

final discoverForMeRepositoryProvider = Provider<DiscoverForMeRepository>(
  (ref) => DiscoverForMeRepositoryImpl(ref.watch(dioProvider)),
  name: 'discoverForMeRepository',
);
