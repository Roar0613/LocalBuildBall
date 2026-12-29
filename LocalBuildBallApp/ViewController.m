//
//  ViewController.m
//  LocalBuildBall
//
#import "ViewController.h"
#import "AppDelegate.h"
#import "ServerClient.h"

@interface ViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UILabel *roomCodeLabel;
@property (nonatomic, strong) UITextField *serverField;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *captureLabel;
@property (nonatomic, strong, nullable) NSTimer *statusTimer;
@end

@implementation ViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    // 全部使用动态系统色，跟随浅色/深色模式，避免深色下白底白字
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    CGFloat w = MIN(self.view.bounds.size.width - 40, 440);
    CGFloat x = (self.view.bounds.size.width - w) / 2.0;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(x, 52, w, 34)];
    title.text = @"王者荣耀 · 悬浮球出装助手";
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textColor = [UIColor labelColor];
    [self.view addSubview:title];

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(x, 90, w, 100)];
    hint.text = @"房间码每次启动随机生成。网站必须输入本机房间码并在本机点「允许」后才能进入房间。\n点击下方绿色按钮后，悬浮球才会出现并置于其他应用之上。点球 →「抓取当前帧」才会上传；长按球隐藏，屏幕正中心三连击唤回。\n退出本 App 或结束进程后，房间与数据会自动销毁，网页会回到输入房间码界面。";
    hint.font = [UIFont systemFontOfSize:12.5];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.numberOfLines = 0;
    [self.view addSubview:hint];

    UILabel *roomTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, 200, w, 22)];
    roomTitle.text = @"本机房间码（每次启动随机生成）";
    roomTitle.font = [UIFont boldSystemFontOfSize:14];
    roomTitle.textColor = [UIColor labelColor];
    [self.view addSubview:roomTitle];

    self.roomCodeLabel = [[UILabel alloc] initWithFrame:CGRectMake(x, 226, w, 64)];
    self.roomCodeLabel.text = [ServerClient roomDisplayCode];
    self.roomCodeLabel.font = [UIFont monospacedSystemFontOfSize:38 weight:UIFontWeightBold];
    self.roomCodeLabel.textAlignment = NSTextAlignmentCenter;
    self.roomCodeLabel.textColor = [UIColor labelColor];
    self.roomCodeLabel.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.roomCodeLabel.layer.cornerRadius = 14;
    self.roomCodeLabel.layer.borderWidth = 1.5;
    self.roomCodeLabel.layer.borderColor = [UIColor colorWithRed:0.17 green:0.48 blue:0.96 alpha:1.0].CGColor;
    self.roomCodeLabel.clipsToBounds = YES;
    [self.view addSubview:self.roomCodeLabel];

    UILabel *roomNote = [[UILabel alloc] initWithFrame:CGRectMake(x, 296, w, 36)];
    roomNote.text = @"网页输入上面房间码 → 本机弹出确认框 → 点「允许」后网页才能进入该房间并读取数据。";
    roomNote.font = [UIFont systemFontOfSize:12.5];
    roomNote.textColor = [UIColor secondaryLabelColor];
    roomNote.numberOfLines = 0;
    [self.view addSubview:roomNote];

    UILabel *serverTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, 344, w, 22)];
    serverTitle.text = @"分析服务器地址";
    serverTitle.font = [UIFont boldSystemFontOfSize:14];
    serverTitle.textColor = [UIColor labelColor];
    [self.view addSubview:serverTitle];

    self.serverField = [[UITextField alloc] initWithFrame:CGRectMake(x, 370, w, 44)];
    self.serverField.text = [ServerClient baseURL];
    self.serverField.textColor = [UIColor labelColor];
    self.serverField.tintColor = [UIColor systemBlueColor];
    self.serverField.borderStyle = UITextBorderStyleRoundedRect;
    self.serverField.keyboardType = UIKeyboardTypeURL;
    self.serverField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.serverField.returnKeyType = UIReturnKeyDone;
    self.serverField.delegate = self;
    self.serverField.placeholder = @"https://你的服务器域名";
    [self.view addSubview:self.serverField];

    UITapGestureRecognizer *dismiss = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(dismissKeyboard)];
    dismiss.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:dismiss];

    UIButton *save = [UIButton buttonWithType:UIButtonTypeSystem];
    save.frame = CGRectMake(x, 428, w, 44);
    save.backgroundColor = [UIColor systemBlueColor];
    save.layer.cornerRadius = 10;
    [save setTitle:@"保存服务器地址" forState:UIControlStateNormal];
    [save setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [save addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:save];

    UIButton *reveal = [UIButton buttonWithType:UIButtonTypeSystem];
    reveal.frame = CGRectMake(x, 480, w, 44);
    reveal.backgroundColor = [UIColor systemGreenColor];
    reveal.layer.cornerRadius = 10;
    [reveal setTitle:@"显示悬浮球并切到后台" forState:UIControlStateNormal];
    [reveal setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [reveal addTarget:self action:@selector(revealTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:reveal];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(x, 536, w, 88)];
    self.statusLabel.font = [UIFont systemFontOfSize:12.5];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.numberOfLines = 0;
    [self.view addSubview:self.statusLabel];

    UILabel *capTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, 636, w, 22)];
    capTitle.text = @"最近一次抓取（悬浮球菜单 → 抓取当前帧）";
    capTitle.font = [UIFont boldSystemFontOfSize:14];
    capTitle.textColor = [UIColor labelColor];
    [self.view addSubview:capTitle];

    self.captureLabel = [[UILabel alloc] initWithFrame:CGRectMake(x, 662, w, 72)];
    self.captureLabel.font = [UIFont systemFontOfSize:12.5];
    self.captureLabel.textColor = [UIColor secondaryLabelColor];
    self.captureLabel.numberOfLines = 0;
    [self.view addSubview:self.captureLabel];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.roomCodeLabel.text = [ServerClient roomDisplayCode];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    __weak typeof(self) weakSelf = self;
    [self.statusTimer invalidate];
    self.statusTimer = [NSTimer scheduledTimerWithTimeInterval:0.4 repeats:YES block:^(NSTimer * _Nonnull timer) {
        [weakSelf refreshStatus];
    }];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.statusTimer invalidate];
    self.statusTimer = nil;
}

- (void)refreshStatus {
    AppDelegate *app = (AppDelegate *)[[UIApplication sharedApplication] delegate];
    if (self.statusLabel.text.length &&
        ([self.statusLabel.text hasPrefix:@"已保存"] || [self.statusLabel.text hasPrefix:@"正在回到桌面"])) return;
    self.statusLabel.text = [NSString stringWithFormat:@"%@\n本机房间码：%@", [app overlayDiagnosticText], [ServerClient roomDisplayCode]];

    // 抓取状态始终跟随最新值（包括失败原因），方便回到 App 时定位问题
    NSString *cap = [[NSUserDefaults standardUserDefaults] stringForKey:@"LBBLastCaptureStatus"];
    self.captureLabel.text = cap.length ? cap : @"暂无记录：点悬浮球菜单「抓取当前帧」后，这里会显示抓帧通道、大小与上传结果。";
}

- (void)saveTapped {
    [self dismissKeyboard];
    NSString *address = [self.serverField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (address.length) [ServerClient setBaseURL:address];
    self.serverField.text = [ServerClient baseURL];
    self.statusLabel.text = [NSString stringWithFormat:@"已保存服务器：%@\n本机房间码：%@", [ServerClient baseURL], [ServerClient roomDisplayCode]];
}

- (void)dismissKeyboard {
    [self.serverField resignFirstResponder];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self dismissKeyboard];
    [self saveTapped];
    return YES;
}

- (BOOL)textFieldShouldBeginEditing:(UITextField *)textField {
    // 悬浮窗持有 key 时，输入前把主窗口重新设为 key，保证键盘正常弹出
    [self.view.window makeKeyAndVisible];
    return YES;
}

- (void)revealTapped {
    [self dismissKeyboard];
    NSString *address = [self.serverField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (address.length) [ServerClient setBaseURL:address];

    AppDelegate *app = (AppDelegate *)[UIApplication sharedApplication].delegate;
    self.statusLabel.text = @"正在回到桌面…若 1 秒后仍停在本页，请直接按 Home 键：悬浮球会保留在其他应用之上。";
    [app requestShowFloatingBall];
}

@end
