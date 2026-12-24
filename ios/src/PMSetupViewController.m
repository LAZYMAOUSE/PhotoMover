#import "PMSetupViewController.h"
#import "PMCore.h"
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <net/if.h>

@implementation PMComputer
+ (NSString *)get:(NSString *)k { return [NSUserDefaults.standardUserDefaults stringForKey:k]; }
+ (void)set:(NSString *)v key:(NSString *)k { [NSUserDefaults.standardUserDefaults setObject:v forKey:k]; }
+ (NSString *)host { return [self get:@"host"]; }
+ (void)setHost:(NSString *)v { [self set:v key:@"host"]; }
+ (NSString *)code { return [self get:@"code"]; }
+ (void)setCode:(NSString *)v { [self set:v key:@"code"]; }
+ (NSString *)name { return [self get:@"name"]; }
+ (void)setName:(NSString *)v { [self set:v key:@"name"]; }
@end

/// 手機所在網段（/24）的其他位址，包含 Wi-Fi、USB 與個人熱點介面。
static NSArray<NSString *> *NeighborAddresses(void) {
    NSMutableOrderedSet *out = [NSMutableOrderedSet orderedSet];
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return @[];
    for (struct ifaddrs *i = list; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !(i->ifa_flags & IFF_UP)) continue;
        if (strncmp(i->ifa_name, "en", 2) != 0 && strncmp(i->ifa_name, "bridge", 6) != 0) continue;
        uint32_t mine = ntohl(((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr);
        for (uint32_t n = 1; n < 255; n++) {
            uint32_t ip = (mine & 0xffffff00) | n;
            if (ip == mine) continue;
            [out addObject:[NSString stringWithFormat:@"%u.%u.%u.%u", ip >> 24, (ip >> 16) & 255, (ip >> 8) & 255, ip & 255]];
        }
    }
    freeifaddrs(list);
    return out.array;
}

@implementation PMSetupViewController {
    NSMutableArray<NSDictionary *> *_found; // {host, name}
    BOOL _searching, _searched, _connecting;
    UITextField *_hostField, *_codeField;
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"連接電腦";
    _found = [NSMutableArray array];
    _hostField = [self fieldWithPlaceholder:@"例如 192.168.1.10" text:PMComputer.host];
    _hostField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    _codeField = [self fieldWithPlaceholder:@"電腦視窗上的 8 碼" text:PMComputer.code];
    _codeField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    if (PMComputer.host) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                             target:self action:@selector(close)];
    } else {
        [self search];
    }
}

- (UITextField *)fieldWithPlaceholder:(NSString *)placeholder text:(NSString *)text {
    UITextField *f = [UITextField new];
    f.placeholder = placeholder;
    f.text = text;
    f.textAlignment = NSTextAlignmentRight;
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.font = [UIFont monospacedSystemFontOfSize:17 weight:UIFontWeightRegular];
    [f addTarget:f action:@selector(resignFirstResponder) forControlEvents:UIControlEventEditingDidEndOnExit];
    return f;
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)search {
    if (_searching) return;
    _searching = YES;
    [_found removeAllObjects];
    [self.tableView reloadData];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.connectionProxyDictionary = @{};
        c.timeoutIntervalForRequest = 2;
        NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
        dispatch_group_t group = dispatch_group_create();
        dispatch_semaphore_t slots = dispatch_semaphore_create(48);
        for (NSString *ip in NeighborAddresses()) {
            dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
            dispatch_group_enter(group);
            NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@:%d/hello", ip, PMDefaultPort]];
            [[session dataTaskWithURL:url completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                id v = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
                if ([v isKindOfClass:NSDictionary.class] && [v[@"app"] isEqual:@"photo-mover"]) {
                    NSString *name = [v[@"name"] isKindOfClass:NSString.class] ? v[@"name"] : ip;
                    dispatch_async(dispatch_get_main_queue(), ^{ [self foundHost:ip name:name]; });
                }
                dispatch_semaphore_signal(slots);
                dispatch_group_leave(group);
            }] resume];
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            [session finishTasksAndInvalidate];
            self->_searching = NO;
            self->_searched = YES;
            [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationNone];
        });
    });
}

- (void)foundHost:(NSString *)host name:(NSString *)name {
    [_found addObject:@{@"host": host, @"name": name}];
    if (_hostField.text.length == 0) _hostField.text = host;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationNone];
}

- (void)connect {
    [self.view endEditing:YES];
    NSString *host = [_hostField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSString *code = PMNormalizeCode(_codeField.text ?: @"");
    if (host.length == 0 || code.length != 8) {
        [self alert:@"還差一點" message:@"請填入電腦位址和 8 碼配對碼。" then:nil];
        return;
    }
    _connecting = YES;
    [self.tableView reloadData];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        PMClient *client = [[PMClient alloc] initWithHost:host code:code];
        NSError *error = nil;
        NSDictionary *info = [client check:&error];
        [client invalidate];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_connecting = NO;
            [self.tableView reloadData];
            if (!info) {
                NSString *hint = error.code == PMErrorNetwork
                    ? @"\n\n請確認：\n• 手機和電腦在同一個 Wi-Fi\n• 電腦端視窗開著\n• 電腦防火牆允許它連線\n• iPhone「設定 › 隱私權與安全性 › 區域網路」已允許（用 LiveContainer 開的話，要允許的是 LiveContainer）" : @"";
                [self alert:@"連線失敗" message:[error.localizedDescription stringByAppendingString:hint] then:nil];
                return;
            }
            PMComputer.host = host;
            PMComputer.code = code;
            PMComputer.name = [info[@"name"] description];
            long long free = [info[@"free"] longLongValue];
            NSString *space = free >= 0 ? [NSString stringWithFormat:@"\n剩餘空間 %@", [NSByteCountFormatter stringFromByteCount:free countStyle:NSByteCountFormatterCountStyleFile]] : @"";
            [self alert:@"已連接" message:[NSString stringWithFormat:@"照片會存到\n%@%@", info[@"folder"], space] then:^{
                void (^done)(void) = self.onDone;
                [self dismissViewControllerAnimated:YES completion:^{ if (done) done(); }];
            }];
        });
    });
}

- (void)alert:(NSString *)title message:(NSString *)message then:(void (^)(void))then {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { if (then) then(); }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - 表格：0 搜尋結果、1 位址與配對碼、2 連線

- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return 3; }

- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s {
    return s == 0 ? _found.count + 1 : s == 1 ? 2 : 1;
}

- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s {
    return s == 0 ? @"同一個 Wi-Fi 上的電腦" : nil;
}

- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
    if (s == 0 && _searched && !_searching && _found.count == 0) {
        return @"沒有找到。第一次使用時，請先允許「區域網路」權限再搜尋一次，或直接輸入位址。";
    }
    return s == 1 ? @"位址和配對碼顯示在電腦端的視窗。" : nil;
}

- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    if (p.section == 0 && p.row < (NSInteger)_found.count) {
        cell.textLabel.text = _found[p.row][@"name"];
        cell.detailTextLabel.text = _found[p.row][@"host"];
        cell.imageView.image = [UIImage systemImageNamed:@"desktopcomputer"];
        if ([_found[p.row][@"host"] isEqual:_hostField.text]) cell.accessoryType = UITableViewCellAccessoryCheckmark;
    } else if (p.section == 1) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UITextField *field = p.row == 0 ? _hostField : _codeField;
        UILabel *label = [UILabel new];
        label.text = p.row == 0 ? @"電腦位址" : @"配對碼";
        [label setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [label setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, field]];
        row.spacing = 12;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:row];
        UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [row.leadingAnchor constraintEqualToAnchor:m.leadingAnchor], [row.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
            [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor], [row.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
            [row.heightAnchor constraintGreaterThanOrEqualToConstant:46],
        ]];
    } else {
        BOOL busy = p.section == 0 ? _searching : _connecting;
        cell.textLabel.text = p.section == 0 ? (busy ? @"搜尋中…" : @"重新搜尋") : (busy ? @"連線中…" : @"連接");
        cell.textLabel.textColor = busy ? UIColor.secondaryLabelColor : self.view.tintColor;
        if (p.section == 2) cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        if (busy) {
            UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spin startAnimating];
            cell.accessoryView = spin;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p {
    [t deselectRowAtIndexPath:p animated:YES];
    if (p.section == 0 && p.row < (NSInteger)_found.count) {
        _hostField.text = _found[p.row][@"host"];
        [t reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationNone];
        if (_codeField.text.length == 0) [_codeField becomeFirstResponder];
    } else if (p.section == 0) {
        [self search];
    } else if (p.section == 1) {
        [p.row == 0 ? _hostField : _codeField becomeFirstResponder];
    } else if (!_connecting) {
        [self connect];
    }
}
@end
