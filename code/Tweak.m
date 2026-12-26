#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>

// 仅在计算器进程加载；通过按钮标题收集按键，不调用计算器私有引擎。
static NSString * const CHStoreKey = @"CalculatorHistory.records";
static NSMutableString *chExpression;
static NSMutableArray<NSDictionary *> *chRecords;
static UIButton *chHistoryButton;
static BOOL chNeedsClear = NO;
static dispatch_queue_t chStoreQueue;
static NSString *chLastResult = nil;
static void CHShowHistory(void);
@interface CHHistoryTarget : NSObject
- (void)showHistory;
@end
@implementation CHHistoryTarget
- (void)showHistory { CHShowHistory(); }
@end
static CHHistoryTarget *chTarget;

static NSString *CHButtonToken(UIButton *button) {
    NSString *s = [button titleForState:UIControlStateNormal];
    if (!s.length) s = button.accessibilityLabel;
    if (!s.length) return nil;
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ map = @{@"×":@"×", @"÷":@"÷", @"−":@"−", @"+":@"+", @"=":@"=", @"AC":@"AC", @"C":@"C", @"%":@"%", @"+/−":@"±", @"±":@"±", @"⌫":@"⌫"}; });
    if (map[s]) return map[s];
    if ([s rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound) return s;
    if ([s isEqualToString:@"."] || [s isEqualToString:@","]) return @".";
    return nil;
}

static void CHShowHistory(void) {
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ CHShowHistory(); }); return; }
    NSMutableString *body = [NSMutableString string];
    NSUInteger start = chRecords.count > 40 ? chRecords.count - 40 : 0;
    for (NSUInteger i = start; i < chRecords.count; i++) [body appendFormat:@"%@\n", chRecords[i][@"text"] ?: @""];
    if (!body.length) [body appendString:@"暂无记录"];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"计算过程历史" message:body preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *vc = chHistoryButton.window.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    [vc presentViewController:a animated:YES completion:nil];
}
static void CHRefreshOverlay(UIView *root) {
    if (!root || !chHistoryButton) return;
    chHistoryButton.frame = CGRectMake(root.safeAreaInsets.left + 12, root.safeAreaInsets.top + 2, MAX(0, root.bounds.size.width - root.safeAreaInsets.left - root.safeAreaInsets.right - 24), 28);
    NSDictionary *last = chRecords.lastObject;
    [chHistoryButton setTitle:last ? [NSString stringWithFormat:@"历史  ·  %@", last[@"text"] ?: @""] : @"历史  ·  暂无记录" forState:UIControlStateNormal];
}
static void CHEnsureOverlay(UIView *root) {
    if (!root || chHistoryButton) return;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    b.accessibilityIdentifier = @"com.minis.calculatorhistory.topHistory";
    if (!chTarget) chTarget = [CHHistoryTarget new];
    [b addTarget:chTarget action:@selector(showHistory) forControlEvents:UIControlEventTouchUpInside];
    UIView *host = root;
    for (UIView *v in root.subviews) {
        NSString *name = NSStringFromClass(v.class).lowercaseString;
        if ([name containsString:@"display"] || [name containsString:@"screen"]) { host = v; break; }
    }
    [host addSubview:b]; chHistoryButton = b; CHRefreshOverlay(root);
}

static NSString *CHCurrentDisplay(UIView *root) {
    if (!root) return @"?";
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count && labels.count < 200) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        if ([v isKindOfClass:UILabel.class] && ((UILabel *)v).text.length && v != chHistoryButton) [labels addObject:(UILabel *)v];
        [stack addObjectsFromArray:v.subviews];
    }
    UILabel *best = nil;
    CGFloat bestScore = -1;
    for (UILabel *l in labels) {
        NSString *t = [l.text stringByReplacingOccurrencesOfString:@"," withString:@""];
        if ([t rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location == NSNotFound) continue;
        CGRect r = [l convertRect:l.bounds toView:root];
        if (CGRectGetMidY(r) > root.bounds.size.height * 0.50) continue;
        CGFloat score = l.font.pointSize * 10.0 + CGRectGetMaxY(r) * 0.01;
        if (score > bestScore) { bestScore = score; best = l; }
    }
    return best ? [best.text stringByReplacingOccurrencesOfString:@"," withString:@""] : @"?";
}

static void CHAddRecord(UIView *root, NSString *lhs) {
    chLastResult = CHCurrentDisplay(root);
    if (!lhs.length) lhs = @"?";
    NSString *text = [NSString stringWithFormat:@"%@ = %@", lhs, chLastResult ?: @"?"];
    [chRecords addObject:@{@"text":text, @"date":@([[NSDate date] timeIntervalSince1970])}];
    if (chRecords.count > 500) [chRecords removeObjectsInRange:NSMakeRange(0, chRecords.count - 500)];
    NSArray *snapshot = [chRecords copy];
    dispatch_async(chStoreQueue, ^{ [[NSUserDefaults standardUserDefaults] setObject:snapshot forKey:CHStoreKey]; });
    CHRefreshOverlay(root);
}

static void (*chOrigSendAction)(id, SEL, SEL, id, UIEvent *);
static void chSendAction(id self, SEL cmd, SEL action, id target, UIEvent *event) {
    UIButton *button = [self isKindOfClass:UIButton.class] ? self : nil;
    NSString *token = button ? CHButtonToken(button) : nil;
    UIView *root = button.window.rootViewController.view;
    NSString *equalsLhs = nil;
    if (token.length && button.window && ![button.accessibilityIdentifier isEqualToString:@"com.minis.calculatorhistory.topHistory"]) {
        CHEnsureOverlay(root);
        if ([token isEqualToString:@"AC"] || [token isEqualToString:@"C"]) {
            [chExpression setString:@""]; chNeedsClear = NO;
        } else if ([token isEqualToString:@"="]) {
            equalsLhs = [chExpression copy];
            [chExpression setString:@""];
            chNeedsClear = YES;
        } else {
            if (chNeedsClear && [token rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound) [chExpression setString:@""];
            chNeedsClear = NO;
            if ([token isEqualToString:@"⌫"]) { if (chExpression.length) [chExpression deleteCharactersInRange:NSMakeRange(chExpression.length-1,1)]; }
            else if ([token isEqualToString:@"±"]) [chExpression appendString:@"(±)"];
            else [chExpression appendFormat:@" %@", token];
        }
        CHRefreshOverlay(root);
    }
    chOrigSendAction(self, cmd, action, target, event);
    if (equalsLhs) {
        __weak UIView *weakRoot = root;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CHAddRecord(weakRoot, equalsLhs);
        });
    }
    if (button && token.length) CHRefreshOverlay(root);
}

__attribute__((constructor)) static void CHInit(void) {
    @autoreleasepool {
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.calculator"]) return;
        chExpression = [NSMutableString string];
        chStoreQueue = dispatch_queue_create("com.minis.calculatorhistory.store", DISPATCH_QUEUE_SERIAL);
        NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:CHStoreKey];
        chRecords = saved ? [saved mutableCopy] : [NSMutableArray array];
        Method m = class_getInstanceMethod(UIControl.class, @selector(sendAction:to:forEvent:));
        if (m) { chOrigSendAction = (void (*)(id, SEL, SEL, id, UIEvent *))method_getImplementation(m); method_setImplementation(m, (IMP)chSendAction); }
    }
}
