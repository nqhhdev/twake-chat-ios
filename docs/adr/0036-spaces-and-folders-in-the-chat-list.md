---
type: ADR
title: "ADR 0036: Create spaces and keep chat folders as the web and Flutter do"
description: "Proposed: spaces and sub-spaces are created with the web's /createRoom body; chat folders use the shared app.twake.chat.folders account data and u.<name> room tags; the public page link needs a build setting and the side service; a tap on the chat preview opens the chat through a UIKit context menu."
tags: [adr, chat-list, spaces, folders]
status: draft
---
# ADR 0036: Create spaces and keep chat folders as the web and Flutter do

**Status:** Proposed, 2026-11-25, for #177, #176, #189 and #132 (epic #112).

## Context
- The web creates spaces and sub-spaces with its own `/createRoom` body (`buildCreateRoomOptions`,
  `src/adapters/matrix/MatrixRoomManagement.ts`); Flutter has `new_space`. iOS could add a channel to a space only.
- The pinned SDK's `CreateRoomParameters` (26.04.01) has `isSpace` but no initial state, so it cannot name the parent
  (`m.space.parent`) or give a sub-space the `restricted` join rule the web gives it.

## Decision: creating a space (#177)
- "New Space" is in the chat list's More menu, beside Mark All as Read: name, description, picture and Public. "New
  Sub-space" is in a space's Add menu, beside New Channel, for people who may edit the space (`editableSpaces`).
- The request is the web's body, built in Domain (`NewSpace.createRoomBody`) and sent to `/createRoom` with the
  client-server API: `creation_content.type` `m.space`; `private_chat` preset, or `public_chat` with `visibility`
  `public` when Public is on; the web's power level overrides (members send call membership, bot commands, poll answers,
  thread resolution and assistant consent; only an owner publishes the public page); the picture, uploaded first, as
  initial `m.room.avatar`. A sub-space adds `m.space.parent` (canonical, `via` the parent's server and the user's),
  and the `restricted` join rule for the parent's members unless it is public; the parent then gets `m.space.child`
  through the SDK (`addChildToSpace`).
- Spaces are created in the clear, as the web creates them; nothing is posted in a new space.
- The new space opens; a new sub-space appears in its parent's page.

## Decision: chat folders (#176)
- Folders are stored as Flutter and the web store them, so the three clients share them: the global account data
  `app.twake.chat.folders` (`{"folders": [...]}`, each a built-in `{builtin, name?, emoji?, color?, hidden?}` or a
  user folder `{name, emoji?, color?, include?, exclude?}`), and the room tag `u.<name>` on each chat picked one by one
  (Flutter `folders_content.dart`, web `src/domain/folders.ts`). A chat is in a folder when it is not in `exclude`, and
  it is tagged or its kind (direct, group, broadcast, bot) is in `include`; spaces are in no folder.
- Writing keeps what this client does not know: unknown keys of a folder and built-ins of a newer client stay, as
  Flutter's `writeFolders(current:)` does. What is saved is the folders shown, then the built-ins not shown, hidden.
- The pinned SDK reads no custom room tag, so the app reads them all in one request: a `/sync` with a filter that
  keeps only the folders account data and each joined room's `m.tag` (`timeout=0`, no timeline, no state). It runs when
  the chat list opens and when the app comes back to the foreground. Tags are written with
  `PUT`/`DELETE /user/{userId}/rooms/{roomId}/tags/u.<name>`; the account data through the SDK.
- One chip per user folder follows the list's filters, in the saved order; the `+` chip creates one. A folder's chip
  menu edits, moves it left or right among the folders, or deletes it (asking first; its chats stay, their tags go).
  The editor has a name, an emoji, the kinds it takes in and the chats, ticked one by one; saving follows Flutter's
  `planEdit`: a ticked chat of a kind not taken in gets the tag, an unticked one of a kind taken in is excluded, a
  rename moves the tags. A chat's long-press menu has a Folders submenu to add it or take it out.
- The built-in folders (unread, broadcasts, directs, spaces, favourites) are kept as read and written back, but the iOS
  chips stay the app's own filters: renaming, hiding or moving a built-in on another client does not change them here.
  Colours are kept, not shown.

## Decision: the public web page link (#189)
- Built on 2026-12-26, when the owner asked (ADR 0026 kept it off until then). Contract of the web (D178, D388, D398,
  D896) and of twake-chat-side-service, which serves the pages:
  - State `app.twake.chat.public_page`, state key `""`, content `{"enabled": true|false}`. The switch sends only this
    event and never changes the room directory (D896).
  - Link `<service>/b/<slug>`, the slug of the canonical address when it is one, else `<service>/b/<room id>` with the
    id escaped as `encodeURIComponent` does. Unlike the web, an address of another server is not used as a slug: the
    service resolves a slug on its own server and would open another room.
  - Offered only for a room that is not direct, not a space, known to be unencrypted, with join rule `public` and
    history `world_readable`: the service serves no other room.
  - "Channel" means what the web means here: any such room, not only a Broadcast (`app.twake.chat.page`).
- The switch shows to an owner (as the web's `isRoomOwner`) who may send that state event, and turning it on asks to
  confirm, naming what the page shows. Others see Copy Public Link only while the page is on.
- Only a missing event (404 `M_NOT_FOUND`) means off. After another failed read the last known value stays; without one
  nothing shows. When the encryption state cannot be read, there is no link, no turning on and no word about the
  channel; turning off stays possible.
- A page left on in a room that no longer qualifies keeps the switch, to turn it off only, without the link.
- `TWAKE_PUBLIC_PAGES_URL` (the web's `PUBLIC_PAGES_URL`) is empty in every build. The feature also needs
  `app.twake.chat.side_service` in the well-known. Without both, nothing shows and nothing is requested. Only `https`.

## Decision: the chat preview (#132)
- PR #154 built the preview: a long press, or a secondary click with a pointer, shows the room's latest messages above
  the menu, read-only and newest last; it sends no read receipt; it closes its timeline when the menu closes; an
  undecryptable message shows the timeline's placeholder; spaces and invitations keep the plain menu; the row has a
  hover effect.
- A tap on the preview opens the chat, as a tap on the row does. SwiftUI's `contextMenu(menuItems:preview:)` gives no
  action for that tap, so a row with a preview uses `UIContextMenuInteraction` (`previewContextMenu` in
  `DesignSystem`), added to the row's list cell. SwiftUI keeps the row, its swipe actions, hover effect and VoiceOver
  actions. The menu is described once and drawn both as a `UIMenu` and as the accessibility actions. Spaces keep
  SwiftUI's menu.
- The cost is one empty view and one interaction for each row on screen, and a dependency on the list drawing its rows
  in `UICollectionViewCell`s: if a later iOS stops doing that, those rows lose their long-press menu and the UI test
  `ChatPreviewFlowTests` fails.

## Consequences
**Good.** A space made on iOS is the same on the web and in Flutter; a folder made on one client shows on the others.
**Costly.** Reading tags costs one filtered `/sync` when the list opens and on each return to the foreground, and a
folder changed on another client shows after that.  The create body is the app's, not the
SDK's: a change of the web's body has to be copied here. The photo picker is a third copy (Room, Settings, ChatList),
since a feature cannot import another (ADR 0005).

## When to revisit
When the SDK's `CreateRoomParameters` takes initial state, send the request through it.
