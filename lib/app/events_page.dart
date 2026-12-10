import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_providers.dart';
import '../core/identity/identity_models.dart';
import '../core/ui/app_copy.dart';

class EventsPage extends ConsumerWidget {
  const EventsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final events = ref.watch(timelineEventsProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(context, 'سجل الأحداث', 'Activity timeline')),
      ),
      body: events.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              '${tr(context, 'تعذر تحميل السجل', 'Could not load timeline')}: $error',
              textAlign: TextAlign.center,
            ),
          ),
        ),
        data: (items) => _TimelineList(events: items),
      ),
    );
  }
}

class _TimelineList extends StatelessWidget {
  final List<TimelineEventRecord> events;

  const _TimelineList({required this.events});

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.timeline_outlined,
                size: 64,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                tr(context, 'لا توجد أحداث بعد', 'No events yet'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                tr(
                  context,
                  'سيظهر هنا تاريخ الإضافة والتعديل والتواصل المؤكد فقط.',
                  'Only confirmed additions, changes, and communications appear here.',
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
      itemCount: events.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final event = events[index];
        return Card(
          child: ListTile(
            leading: CircleAvatar(
              child: Icon(_iconForEvent(event.eventType)),
            ),
            title: Text(event.title),
            subtitle: Text(
              '${event.description}\n${_displayUtc(event.occurredAtUtc)}',
            ),
            isThreeLine: true,
            trailing: event.isVerified
                ? const Icon(Icons.verified_outlined, size: 20)
                : const Icon(Icons.schedule_outlined, size: 20),
          ),
        );
      },
    );
  }

  static IconData _iconForEvent(String eventType) {
    if (eventType.contains('communication')) {
      return Icons.forum_outlined;
    }
    if (eventType.contains('transfer')) {
      return Icons.swap_horiz;
    }
    if (eventType.contains('archive')) {
      return Icons.archive_outlined;
    }
    if (eventType.contains('trust')) {
      return Icons.verified_user_outlined;
    }
    return Icons.person_outline;
  }

  static String _displayUtc(String value) {
    final parsed = DateTime.tryParse(value)?.toLocal();
    if (parsed == null) {
      return value;
    }
    final month = parsed.month.toString().padLeft(2, '0');
    final day = parsed.day.toString().padLeft(2, '0');
    final hour = parsed.hour.toString().padLeft(2, '0');
    final minute = parsed.minute.toString().padLeft(2, '0');
    return '$day/$month/${parsed.year} $hour:$minute';
  }
}
