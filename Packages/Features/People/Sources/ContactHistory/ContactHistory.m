#import "ContactHistory.h"

BOOL TWKContactHistoryExpired(CNContactStore *store, NSData *token) {
  CNChangeHistoryFetchRequest *request = [CNChangeHistoryFetchRequest new];
  request.startingToken = token;
  CNFetchResult<NSEnumerator<CNChangeHistoryEvent *> *> *result =
      [store enumeratorForChangeHistoryFetchRequest:request error:nil];
  if (result == nil) {
    return YES;
  }
  return [result.value.nextObject isKindOfClass:CNChangeHistoryDropEverythingEvent.class];
}
