#import "Headers.h"
#import "../MxSettingsHelpers.h"
#import "../Logger/Logger.h"
#import <objc/runtime.h>

static NSString *mxLocationText(NSString *ru, NSString *en) {
  return [MxEffectiveLanguageCode() isEqualToString:@"ru"] ? ru : en;
}

@interface LocationSelector ()
@property(nonatomic, strong) MKMapView *mapView;
@end

@implementation LocationSelector

- (void)viewDidLoad {
  [super viewDidLoad];

  [self setupMapView];
  [self setupCloseButton];
  [self setupMapSelectorSegment];
  [self loadDefaultLocation];
}

- (void)setupMapView {
  self.mapView = [[MKMapView alloc] initWithFrame:self.view.bounds];
  self.mapView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.mapView.delegate = self;
  [self.view addSubview:self.mapView];

  UITapGestureRecognizer *tapGesture =
      [[UITapGestureRecognizer alloc] initWithTarget:self
                                              action:@selector(handleMapTap:)];
  [self.mapView addGestureRecognizer:tapGesture];
}

- (void)setupCloseButton {
  UIButton *closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
  [closeButton setImage:[UIImage systemImageNamed:@"xmark.square.fill"]
               forState:UIControlStateNormal];
  closeButton.tintColor = [UIColor redColor];
  [closeButton sizeToFit];
  closeButton.accessibilityLabel = [MxLocalization localizedStringForKey:@"CLOSE"] ?: @"Close";
  [closeButton addTarget:self
                  action:@selector(closeButtonTapped)
        forControlEvents:UIControlEventTouchUpInside];

  UIBarButtonItem *closeBarButtonItem =
      [[UIBarButtonItem alloc] initWithCustomView:closeButton];
  self.navigationItem.leftBarButtonItem = closeBarButtonItem;
}

- (void)closeButtonTapped {
  [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

- (void)setupMapSelectorSegment {
  NSArray *mapTypes = @[mxLocationText(@"Карта", @"Map"),
      mxLocationText(@"Спутник", @"Satellite"), mxLocationText(@"Гибрид", @"Hybrid")];
  UISegmentedControl *segmentControl =
      [[UISegmentedControl alloc] initWithItems:mapTypes];
  segmentControl.selectedSegmentIndex = 0;

  [segmentControl addTarget:self
                     action:@selector(mapTypeChanged:)
           forControlEvents:UIControlEventValueChanged];

  segmentControl.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:segmentControl];

  [NSLayoutConstraint activateConstraints:@[
    [segmentControl.leadingAnchor
        constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor
                       constant:16],
    [segmentControl.trailingAnchor
        constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor
                       constant:-16],
    [segmentControl.bottomAnchor
        constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor
                       constant:-12],
    [segmentControl.heightAnchor constraintEqualToConstant:32]
  ]];
}

- (void)mapTypeChanged:(UISegmentedControl *)sender {
  switch (sender.selectedSegmentIndex) {
  case 0:
    self.mapView.mapType = MKMapTypeStandard;
    break;
  case 1:
    self.mapView.mapType = MKMapTypeSatellite;
    break;
  case 2:
    self.mapView.mapType = MKMapTypeHybrid;
    break;
  default:
    break;
  }
}

- (void)loadDefaultLocation {
  double savedLatitude = 0.0;
  double savedLongitude = 0.0;

  CLLocationCoordinate2D centerCoordinate;
  if (mxReadSavedFakeCoordinate([NSUserDefaults standardUserDefaults],
                                &savedLatitude, &savedLongitude)) {
    centerCoordinate =
        CLLocationCoordinate2DMake(savedLatitude, savedLongitude);
    // Add a pin for the saved location
    [self addPinAtCoordinate:centerCoordinate
                   withTitle:mxLocationText(@"Последняя выбранная точка", @"Last Selected Location")];
  } else {
    // Camera preview only — never saved or treated as a user-selected point.
    centerCoordinate = CLLocationCoordinate2DMake(37.7749, -122.4194);
  }

  MKCoordinateRegion region =
      MKCoordinateRegionMakeWithDistance(centerCoordinate, 5000, 5000);
  [self.mapView setRegion:region animated:YES];
}

- (void)handleMapTap:(UITapGestureRecognizer *)gesture {
  // Get the tap location
  CGPoint touchPoint = [gesture locationInView:self.mapView];

  // Convert to map coordinates
  CLLocationCoordinate2D coordinate = [self.mapView convertPoint:touchPoint
                                            toCoordinateFromView:self.mapView];
  if (!mxIsValidCoordinate(coordinate.latitude, coordinate.longitude)) {
    MX_LOG_WARN(MxLogCatLocation, "Map tap rejected", "invalid_coord");
    return;
  }

  // Add a pin at the selected location
  [self addPinAtCoordinate:coordinate withTitle:mxLocationText(@"Выбранная точка", @"Selected Location")];

  // Save the selected location as doubles to UserDefaults
  if (mxSaveFakeCoordinate([NSUserDefaults standardUserDefaults],
                           coordinate.latitude, coordinate.longitude)) {
    MX_LOG_INFO(MxLogCatLocation, "Fake location point saved");
  } else {
    MX_LOG_ERROR(MxLogCatLocation, "Fake location save failed", "invalid_coord");
  }

  [[NSNotificationCenter defaultCenter]
      postNotificationName:@"MxLocationChanged"
                    object:nil];

  if (self.onLocationSelected) {
    self.onLocationSelected(coordinate);
  }
}

- (void)addPinAtCoordinate:(CLLocationCoordinate2D)coordinate
                 withTitle:(NSString *)title {
  MKPointAnnotation *annotation = [[MKPointAnnotation alloc] init];
  annotation.coordinate = coordinate;
  annotation.title = title;

  [self.mapView removeAnnotations:self.mapView.annotations];
  [self.mapView addAnnotation:annotation];
}

@end
