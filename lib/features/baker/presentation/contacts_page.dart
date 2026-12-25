import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/baker_operations_repository.dart';
import '../domain/baker_operations.dart';

/// The bakery's private contacts. With [picking], a tap returns the contact.
class ContactsPage extends ConsumerStatefulWidget {
  const ContactsPage({this.picking = false, super.key});
  final bool picking;
  @override
  ConsumerState<ContactsPage> createState() => _ContactsPageState();
}

class _ContactsPageState extends ConsumerState<ContactsPage> {
  Timer? typing;
  String search = '';

  @override
  void dispose() {
    typing?.cancel();
    super.dispose();
  }

  Future<void> edit([BakerContact? contact]) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _ContactForm(contact),
    );
    if (changed == true && mounted) ref.invalidate(bakerContactsProvider);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.picking ? 'Choose a contact' : 'Your contacts'),
    ),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text('Only you can see these contacts and notes.'),
        const SizedBox(height: 16),
        TextField(
          maxLength: 100,
          onChanged: (value) {
            typing?.cancel();
            typing = Timer(const Duration(milliseconds: 400), () {
              if (mounted) setState(() => search = value.trim());
            });
          },
          decoration: const InputDecoration(
            labelText: 'Search contacts',
            counterText: '',
            prefixIcon: Icon(Icons.search),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: edit,
          icon: const Icon(Icons.person_add_alt),
          label: const Text('Add contact'),
        ),
        const SizedBox(height: 12),
        ref
            .watch(bakerContactsProvider(search))
            .when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) => Column(
                children: [
                  Text(
                    error is BakerOperationsFailure
                        ? error.message
                        : 'Could not load contacts.',
                  ),
                  TextButton(
                    onPressed: () => ref.invalidate(bakerContactsProvider),
                    child: const Text('Retry'),
                  ),
                ],
              ),
              data: (contacts) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (contacts.isEmpty)
                    Text(
                      search.isEmpty
                          ? 'No contacts yet.'
                          : 'No contacts match your search.',
                    ),
                  for (final contact in contacts)
                    Card(
                      child: ListTile(
                        title: Text(contact.name),
                        subtitle: Text(
                          [
                            contact.phone,
                            if (contact.notes.isNotEmpty) contact.notes,
                          ].join('\n'),
                        ),
                        onTap: () => widget.picking
                            ? Navigator.pop(context, contact)
                            : edit(contact),
                      ),
                    ),
                  if (contacts.length == 100)
                    const Text('Showing 100 contacts. Search to find others.'),
                ],
              ),
            ),
      ],
    ),
  );
}

class _ContactForm extends ConsumerStatefulWidget {
  const _ContactForm(this.contact);
  final BakerContact? contact;
  @override
  ConsumerState<_ContactForm> createState() => _ContactFormState();
}

class _ContactFormState extends ConsumerState<_ContactForm> {
  late final name = TextEditingController(text: widget.contact?.name);
  late final phone = TextEditingController(text: widget.contact?.phone);
  late final notes = TextEditingController(text: widget.contact?.notes);
  bool busy = false, confirmDelete = false;
  String? message;

  @override
  void dispose() {
    name.dispose();
    phone.dispose();
    notes.dispose();
    super.dispose();
  }

  Future<void> run(
    Future<void> Function(BakerOperationsRepository) action,
  ) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await action(await ref.read(bakerOperationsRepositoryProvider.future));
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          busy = false;
          message = error is BakerOperationsFailure
              ? error.message
              : 'Could not save. Check your connection and retry.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final contact = widget.contact;
    return AlertDialog(
      scrollable: true,
      title: Text(contact == null ? 'Add contact' : 'Edit contact'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          TextField(
            controller: name,
            maxLength: 100,
            decoration: const InputDecoration(
              labelText: 'Name',
              counterText: '',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: phone,
            maxLength: 40,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Phone',
              counterText: '',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: notes,
            maxLength: 2000,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(
              labelText: 'Notes',
              counterText: '',
              hintText: 'For example allergies',
            ),
          ),
          if (message != null)
            Semantics(liveRegion: true, child: Text(message!)),
        ],
      ),
      actions: [
        if (contact != null)
          TextButton(
            onPressed: busy
                ? null
                : confirmDelete
                ? () =>
                      run((repository) => repository.deleteContact(contact.id))
                : () => setState(() => confirmDelete = true),
            child: Text(confirmDelete ? 'Tap again to delete' : 'Delete'),
          ),
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: busy
              ? null
              : () => run(
                  (repository) => repository.saveContact(
                    id: contact?.id,
                    name: name.text.trim(),
                    phone: phone.text.trim(),
                    notes: notes.text.trim(),
                  ),
                ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
