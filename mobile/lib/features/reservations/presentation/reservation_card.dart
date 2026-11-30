import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/time/app_time.dart';
import '../../../core/widgets/ui.dart';
import '../../../shared/models/reservation.dart';

class ReservationCard extends StatelessWidget {
  const ReservationCard({
    super.key,
    required this.reservation,
    this.showRequester = false,
  });

  final Reservation reservation;
  final bool showRequester;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => context.push('/reservations/${reservation.id}'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      reservation.reference.isEmpty
                          ? 'Reservation #${reservation.id}'
                          : reservation.reference,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.grey.shade600,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  StatusChip(
                    status: reservation.status,
                    label: reservation.statusLabel,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                reservation.eventName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(
                    Icons.place_outlined,
                    size: 15,
                    color: AppTheme.brand,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      reservation.facility,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  const Icon(Icons.schedule, size: 15, color: AppTheme.brand),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      '${AppTime.dateLong(reservation.date)} • '
                      '${AppTime.time12(reservation.startTime)} – '
                      '${AppTime.time12(reservation.endTime)}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ),
                ],
              ),
              if (showRequester && reservation.organization.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(
                      Icons.business_outlined,
                      size: 15,
                      color: AppTheme.brand,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        reservation.organization,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (reservation.changesRequested) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'GSO requested changes. Review and resubmit.',
                    style: TextStyle(
                      color: Color(0xFF9A5B13),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
