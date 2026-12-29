//
//  ViewController.m
//  LocalBuildBall
//
#import "ViewController.h"
#import "AppDelegate.h"
#import "ServerClient.h"

@interface ViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UITextField *serverField;
@property (nonatomic, strong) UITextField *roomField;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation ViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.96 alpha:1];

    CGFloat w = MIN(self.view.bounds.size.width - 40, 440);
    CGFloat x = (self.view.bounds.size.width - w) / 2.0;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(x, 56, w, 34)];
    title.text = @"王者荣耀 · 悬浮球出装助手";
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textColor = [UIColor labelColor];
    [self.view addSubview:title];

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(x, 96, w, 108)];
    hint.text = @"首次打开请填写分析服务器地址与房间码并保存，再点「显示悬浮球并切到后台」：本页会自动退到后台，屏幕只留悬浮球，直接回游戏使用。\n\n点球 →「抓取当前帧」自动上传并识别敌我英雄与装备；点球 →「退出」关闭。\n长按球 1 秒隐藏；隐藏后在屏幕正中心三连击唤回。";
    hint.font = [UIFont systemFontOfSize:13];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.numberOfLines = 0;
    [self.view addSubview:hint];

    UILabel *serverTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, 212, w, 22)];
    serverTitle.text = @"分析服务器地址";
    serverTitle.font = [UIFont boldSystemFontOfSize:14];
    [self.view addSubview:serverTitle];

    self.serverField = [[UITextField alloc] initWithFrame:CGRectMake(x, 238, w, 44)];
    self.serverField.text = [ServerClient baseURL];
    self.serverField.borderStyle = UITextBorderStyleRoundedRect;
    self.serverField.keyboardType = UIKeyboardTypeURL;
    self.serverField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.serverField.returnKeyType = UIReturnKeyDone;
    self.serverField.delegate = self;
    self.serverField.placeholder = @"https://你的服务器域名";
    [self.view addSubview:self.serverField];

    UILabel *roomTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, 292, w, 22)];
    roomTitle.text = @"房间码（多台设备共用服务器时隔离数据，留空 = 公共房间）";
    roomTitle.font = [UIFont boldSystemFontOfSize:14];
    [self.view addSubview:roomTitle];

    self.roomField = [[UITextField alloc] initWithFrame:CGRectMake(x, 318, w, 44)];
    self.roomField.text = [[ServerClient roomCode] uppercaseString];
    self.roomField.borderStyle = UITextBorderStyleRoundedRect;
    self.roomField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    self.roomField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.roomField.spellCheckingType = UITextSpellCheckingTypeNo;
    self.roomField.returnKeyType = UIReturnKeyDone;
    self.roomField.delegate = self;
    self.roomField.placeholder = @"例如 A7K2M9";
    [self.view addSubview:self.roomField];

    UILabel *roomHint = [[UILabel alloc] initWithFrame:CGRectMake(x, 366, w, 30)];
    roomHint.text = @"与网页右上角「房间」填同一个码，网站就只显示这台 iPad 的对局；两台设备用不同码互不干扰。";
    roomHint.font = [UIFont systemFontOfSize:11.5];
    roomHint.textColor = [UIColor secondaryLabelColor];
    roomHint.numberOfLines = 0;
    [self.view addSubview:roomHint];

    UITapGestureRecognizer *dismiss = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(dismissKeyboard)];
    dismiss.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:dismiss];

    UIButton *save = [UIButton buttonWithType:UIButtonTypeSystem];
    save.frame = CGRectMake(x, 406, w, 44);
    save.backgroundColor = [UIColor systemBlueColor];
    save.layer.cornerRadius = 10;
    [save setTitle:@"保存服务器地址与房间码" forState:UIControlStateNormal];
    [save setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [save addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:save];

    UIButton *reveal = [UIButton buttonWithType:UIButtonTypeSystem];
    reveal.frame = CGRectMake(x, 458, w, 44);
    reveal.backgroundColor = [UIColor systemGreenColor];
    reveal.layer.cornerRadius = 10;
    [reveal setTitle:@"显示悬浮球并切到后台" forState:UIControlStateNormal];
    [reveal setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [reveal addTarget:self action:@selector(revealTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:reveal];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(x, 512, w, 54)];
    self.statusLabel.font = [UIFont systemFontOfSize:12.5];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.numberOfLines = 0;
    [self.view addSubview:self.statusLabel];
}

- (NSString *)trimmedText:(UITextField *)field {
    return [field.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (NSString *)roomDisplay {
    NSString *room = [ServerClient roomCode];
    return room.length ? [room uppercaseString] : @"公共";
}

- (void)saveTapped {
    [self dismissKeyboard];
    [ServerClient setBaseURL:[self trimmedText:self.serverField] ?: @""];
    [ServerClient setRoomCode:[self trimmedText:self.roomField] ?: @""];
    self.serverField.text = [ServerClient baseURL];
    self.roomField.text = [[ServerClient roomCode] uppercaseString];
    self.statusLabel.text = [NSString stringWithFormat:@"已保存\n服务器：%@ ｜ 房间：%@", [ServerClient baseURL], [self roomDisplay]];
}

- (void)dismissKeyboard {
    [self.serverField resignFirstResponder];
    [self.roomField resignFirstResponder];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self dismissKeyboard];
    [self saveTapped];
    return YES;
}

- (void)revealTapped {
    [self dismissKeyboard];
    NSString *address = [self trimmedText:self.serverField];
    if (address.length) [ServerClient setBaseURL:address];
    [ServerClient setRoomCode:[self trimmedText:self.roomField] ?: @""];

    AppDelegate *app = (AppDelegate *)[UIApplication sharedApplication].delegate;
    self.statusLabel.text = @"正在创建悬浮球并自动切到后台…";
    // 此刻才安装系统级浮窗 scene；SceneDelegate 连接完成后会发出
    // LBOverlaySceneReadyNotification，由 AppDelegate 显示球并挂起主 app。
    [app installFloatingScene];
}

@end
