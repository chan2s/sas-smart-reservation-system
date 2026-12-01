import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/network/api_client.dart';
import '../core/network/connectivity_service.dart';
import '../core/storage/token_store.dart';
import '../features/admin/data/admin_repository.dart';
import '../features/auth/data/auth_repository.dart';
import '../features/auth/presentation/auth_controller.dart';
import '../features/catalog/data/catalog_repository.dart';
import '../features/notifications/data/notification_repository.dart';
import '../features/offline/data/app_database.dart';
import '../features/offline/data/cache_repository.dart';
import '../features/offline/data/queue_repository.dart';
import '../features/public_reservation/data/public_repository.dart';
import '../features/reservations/data/reservation_repository.dart';
import 'models/dashboard.dart';
import 'models/equipment.dart';
import 'models/facility.dart';
import 'models/notification.dart';
import 'models/reservation.dart';

final tokenStoreProvider = Provider<TokenStore>((ref) => TokenStore());

final connectivityServiceProvider = Provider<ConnectivityService>(
  (ref) => PlatformConnectivityService(),
);

/// Bumped after a successful synchronization. Providers that are currently on
/// screen watch this and refresh; providers that are not mounted are left
/// alone (invalidating them directly would mount and fetch them).
final syncRevisionProvider = StateProvider<int>((ref) => 0);

final apiClientProvider = Provider<ApiClient>((ref) {
  final client = ApiClient(tokenStore: ref.watch(tokenStoreProvider));
  ref.onDispose(client.dispose);
  return client;
});

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase(openAppDatabase());
  ref.onDispose(db.close);
  return db;
});

final cacheRepositoryProvider = Provider<CacheRepository>(
  (ref) => CacheRepository(ref.watch(appDatabaseProvider)),
);

final queueRepositoryProvider = Provider<QueueRepository>(
  (ref) => QueueRepository(ref.watch(appDatabaseProvider)),
);

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(
    client: ref.watch(apiClientProvider),
    tokens: ref.watch(tokenStoreProvider),
    cache: ref.watch(cacheRepositoryProvider),
  ),
);

final publicRepositoryProvider = Provider<PublicRepository>(
  (ref) => PublicRepository(ref.watch(apiClientProvider)),
);

final reservationRepositoryProvider = Provider<ReservationRepository>(
  (ref) => ReservationRepository(
    ref.watch(apiClientProvider),
    cache: ref.watch(cacheRepositoryProvider),
  ),
);

final catalogRepositoryProvider = Provider<CatalogRepository>(
  (ref) => CatalogRepository(
    ref.watch(apiClientProvider),
    cache: ref.watch(cacheRepositoryProvider),
  ),
);

final notificationRepositoryProvider = Provider<NotificationRepository>(
  (ref) => NotificationRepository(
    ref.watch(apiClientProvider),
    cache: ref.watch(cacheRepositoryProvider),
  ),
);

final adminRepositoryProvider = Provider<AdminRepository>(
  (ref) => AdminRepository(ref.watch(apiClientProvider)),
);

// --- Read providers --------------------------------------------------------

// Offline-first read providers: the cached value is emitted first, then the
// refreshed server value. Screens keep using the same AsyncValue API.
final facilitiesProvider = StreamProvider.autoDispose<List<Facility>>(
  (ref) => ref.watch(catalogRepositoryProvider).watchFacilities(),
);

final facilityProvider = StreamProvider.autoDispose.family<Facility, int>(
  (ref, id) => ref.watch(catalogRepositoryProvider).watchFacility(id),
);

final equipmentListProvider = StreamProvider.autoDispose<List<Equipment>>(
  (ref) => ref.watch(catalogRepositoryProvider).watchEquipment(),
);

final equipmentProvider = StreamProvider.autoDispose.family<Equipment, int>(
  (ref, id) => ref.watch(catalogRepositoryProvider).watchEquipmentItem(id),
);

final equipmentCategoriesProvider =
    FutureProvider.autoDispose<List<EquipmentCategory>>(
      (ref) => ref.watch(catalogRepositoryProvider).equipmentCategories(),
    );

class ResourceQuery {
  const ResourceQuery({
    required this.facilityId,
    this.date,
    this.start,
    this.end,
    this.publicFlow = false,
  });

  final int facilityId;
  final String? date;
  final String? start;
  final String? end;
  final bool publicFlow;

  @override
  bool operator ==(Object other) =>
      other is ResourceQuery &&
      other.facilityId == facilityId &&
      other.date == date &&
      other.start == start &&
      other.end == end &&
      other.publicFlow == publicFlow;

  @override
  int get hashCode => Object.hash(facilityId, date, start, end, publicFlow);
}

final facilityResourcesProvider = StreamProvider.autoDispose
    .family<List<FacilityResource>, ResourceQuery>((ref, query) {
      if (query.publicFlow) {
        return Stream.fromFuture(
          ref
              .watch(publicRepositoryProvider)
              .facilityResources(
                query.facilityId,
                date: query.date,
                start: query.start,
                end: query.end,
              ),
        );
      }
      final user = ref.watch(authControllerProvider).valueOrNull;
      final repository = ref.watch(reservationRepositoryProvider);
      if (user == null) {
        return Stream.fromFuture(
          repository.facilityResources(
            query.facilityId,
            date: query.date,
            start: query.start,
            end: query.end,
          ),
        );
      }
      return repository.watchFacilityResources(
        ownerId: user.id,
        facilityId: query.facilityId,
        date: query.date,
        start: query.start,
        end: query.end,
      );
    });

class ReservationQuery {
  const ReservationQuery({
    this.status,
    this.requesterType,
    this.search,
    this.from,
    this.to,
    this.page = 1,
  });

  final String? status;
  final String? requesterType;
  final String? search;
  final String? from;
  final String? to;
  final int page;

  @override
  bool operator ==(Object other) =>
      other is ReservationQuery &&
      other.status == status &&
      other.requesterType == requesterType &&
      other.search == search &&
      other.from == from &&
      other.to == to &&
      other.page == page;

  @override
  int get hashCode =>
      Object.hash(status, requesterType, search, from, to, page);
}

final reservationsProvider = FutureProvider.autoDispose
    .family<ReservationPage, ReservationQuery>((ref, query) {
      ref.watch(syncRevisionProvider);
      return ref
          .watch(reservationRepositoryProvider)
          .list(
            status: query.status,
            requesterType: query.requesterType,
            search: query.search,
            from: query.from,
            to: query.to,
            page: query.page,
          );
    });

final reservationDetailProvider = FutureProvider.autoDispose
    .family<Reservation, int>(
      (ref, id) => ref.watch(reservationRepositoryProvider).detail(id),
    );

final reservationCountsProvider = FutureProvider.autoDispose<Map<String, int>>(
  (ref) => ref.watch(reservationRepositoryProvider).counts(),
);

final dashboardProvider = StreamProvider.autoDispose<DashboardSummary>((ref) {
  ref.watch(syncRevisionProvider);
  final user = ref.watch(authControllerProvider).valueOrNull;
  if (user == null) return const Stream<DashboardSummary>.empty();
  return ref.watch(catalogRepositoryProvider).watchSummary(user.id);
});

final notificationsProvider = StreamProvider.autoDispose<NotificationPage>((
  ref,
) {
  final user = ref.watch(authControllerProvider).valueOrNull;
  if (user == null) return const Stream<NotificationPage>.empty();
  return ref.watch(notificationRepositoryProvider).watch(user.id);
});

final defaultInternalOrganizationsProvider = FutureProvider.autoDispose(
  (ref) => ref.watch(publicRepositoryProvider).internalOrganizations(),
);

final availablePublicCatalogProvider = FutureProvider.autoDispose(
  (ref) => ref.watch(publicRepositoryProvider).catalog(),
);
