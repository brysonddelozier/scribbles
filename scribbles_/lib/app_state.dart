import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart'
    hide EmailAuthProvider, PhoneAuthProvider;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_ui_auth/firebase_ui_auth.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:scribbles/objects/canvas.dart';
import 'package:scribbles/objects/palette.dart';
import 'package:scribbles/objects/post.dart';
import 'package:scribbles/objects/user.dart';

import 'firebase_options.dart';
import 'storage.dart';

class ApplicationState extends ChangeNotifier {
  ApplicationState() {
    future = completedLoad.future;
    unawaited(init());
  }

  bool _loggedIn = false;
  bool get loggedIn => _loggedIn;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  StreamSubscription<User?>? _authSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _profilesSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _postsSubscription;
  bool _disposed = false;
  Completer<void> completedLoad = Completer();
  late Future<void> future;
  void Function()? callback;

  Future<void> init() async {
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );

      FirebaseUIAuth.configureProviders([EmailAuthProvider()]);

      _authSubscription = FirebaseAuth.instance.userChanges().listen(
        (user) {
          _loggedIn = user != null;
          Storage.data.loggedIn = loggedIn;
          if (_loggedIn) {
            Storage.data.currentUserID = user!.uid;
          } else {
            Storage.data.currentUserID = null;
          }
          notifyListeners();
        },
        onError: (Object error, StackTrace stackTrace) {
          _reportError('Authentication', error, stackTrace);
        },
      );

      _profilesSubscription = FirebaseFirestore.instance
          .collection('profiles')
          .snapshots()
          .listen(
            (snapshot) {
              try {
                final tempData = <String, ScribbleUser>{};
                for (final document in snapshot.docs) {
                  final data = document.data();
                  tempData[document.id] = ScribbleUser(
                    username: data['Username'] as String? ?? 'John Doe',
                    likedPosts: List<String>.from(
                      data['likes'] as List<dynamic>? ?? const [],
                    ),
                    buttonColor: data['ButtonColor'] == null ? 0xFFEB585A : data['ButtonColor'] as int,
                  );
                }
                Storage.data.profiles = tempData;
                notifyListeners();
              } catch (error, stackTrace) {
                _reportError('Profiles data', error, stackTrace);
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              _reportError('Profiles', error, stackTrace);
            },
          );

      _postsSubscription = FirebaseFirestore.instance
          .collection('posts')
          .snapshots()
          .listen(
            (snapshot) {
              try {
                final tempData = <String, Post>{};
                for (final document in snapshot.docs) {
                  final data = document.data();
                  final tempPost = Post(
                    id: document.id,
                    parentID: data['parentID'],
                    timeStamp: data['timeStamp'],
                    canvas: ScribbleCanvas.withLayers(
                      layers: [
                        for (final layer in data['layers'])
                          ScribbleLayer.withDrawing(
                            palette: ColorPalette(key: layer['palette']),
                            width: layer['width'] as int,
                            height: layer['height'] as int,
                            drawing: List<int>.from(
                              layer['drawing'] as List<dynamic>,
                            ),
                          ),
                      ],
                      palette: ColorPalette(key: data['user']),
                    ),
                    user: data['user'],
                    likeCount: (data['likes'] as int?) ?? 0,
                  );
                  tempData[document.id] = tempPost;
                }
                Storage.data.posts = tempData;
                Storage.data.sortedPosts = tempData;

                if (!completedLoad.isCompleted) completedLoad.complete();

                notifyListeners();

                if (callback != null) callback!();

              } catch (error, stackTrace) {
                _reportError('Posts data', error, stackTrace);
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              _reportError('Posts', error, stackTrace);
            },
          );
    } catch (error, stackTrace) {
      _reportError('Firebase initialization', error, stackTrace);
    }
  }

  Future<void> createPost(ScribbleCanvas canvas, String parentID) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw StateError('You must be signed in to post.');
    }

    final postRef = FirebaseFirestore.instance.collection('posts').doc();
    final post = Post(
      id: postRef.id,
      parentID: parentID,
      timeStamp: DateTime.now().millisecondsSinceEpoch,
      canvas: canvas,
      user: user.uid,
      likeCount: 0,
    );

    await writePost(post);
  }

  Future<void> writePost(Post post) async {
    final postDoc = FirebaseFirestore.instance.collection('posts').doc(post.id);
    try {
      await postDoc.set({
        'user': post.user,
        'timeStamp': post.timeStamp,
        'parentID': post.parentID,
        'likes': post.likeCount,
        'layers': [
          for (final layer in post.canvas.layers)
            {
              'drawing': layer.drawing,
              'height': layer.height,
              'palette': layer.palette.key,
              'width': layer.width,
            },
        ],
      });
    } catch (error, stackTrace) {
      _reportError('Saving post', error, stackTrace);
      rethrow;
    }
  }

  // id should be that of the current user, immutable
  // username can be changed freely
  // pfp is the ID of the post displayed as a profile picture (not sure if we will implement this in time)
  void writeProfile(String username, String pfp, List<String> likes, int buttonColor) {
    final profileDoc = FirebaseFirestore.instance
        .collection('profiles')
        .doc(FirebaseAuth.instance.currentUser!.uid);
    profileDoc.set({
      'Username': username,
      'pfp': pfp,
      'likes': likes,
      'ButtonColor': buttonColor,
    }, SetOptions(merge: true));
  }

  void clearError() {
    _errorMessage = null;
    notifyListeners();
  }

  void _reportError(String source, Object error, StackTrace stackTrace) {
    if (_disposed) return;

    final detail = error is FirebaseException
        ? error.message ?? error.code
        : error.toString();
    _errorMessage = '$source: $detail';
    debugPrint('$_errorMessage\n$stackTrace');
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_authSubscription?.cancel());
    unawaited(_profilesSubscription?.cancel());
    unawaited(_postsSubscription?.cancel());
    super.dispose();
  }

  Future<void> changeUsername(String? newUsername) async {
    final userID = FirebaseAuth.instance.currentUser?.uid;

      await FirebaseFirestore.instance
          .collection('profiles')
          .doc(userID)
          .update({'Username': newUsername ?? 'John Doe'});
  }

  Future<void> addLike(String postID) async {
    final user = FirebaseAuth.instance.currentUser;

    if (user == null) {
      throw StateError('You must be signed in to like a post.');
    }

    final firestore = FirebaseFirestore.instance;

    final profileDoc = firestore
        .collection('profiles')
        .doc(user.uid);

    final postDoc = firestore
        .collection('posts')
        .doc(postID);

    await firestore.runTransaction((transaction) async {
      final profile = await transaction.get(profileDoc);
      final post = await transaction.get(postDoc);

      if (!post.exists) {
        throw StateError('This post no longer exists.');
      }

      final likes = List<String>.from(
        profile.data()?['likes'] ?? [],
      );

      if (!likes.contains(postID)) {

        if (!profile.exists) {
          transaction.set(profileDoc, {
            'Username': user.displayName ?? 'John Doe',
            'pfp': '',
            'likes': [postID],
            'ButtonColor': 0xFFEB585A,
          });
        } else {
          transaction.update(profileDoc, {
            'likes': FieldValue.arrayUnion([postID]),
          });
        }

        transaction.update(postDoc, {
          'likes': FieldValue.increment(1),
        });
      }
    });
  }
  bool? liked(String postID) {
  return Storage.data.profiles[Storage.data.currentUserID]
      ?.likedPosts.contains(postID);
  }
  Future<void> changeButtonColor(int? newButtonColor) async {
  final userID = FirebaseAuth.instance.currentUser?.uid;

  await FirebaseFirestore.instance
      .collection('profiles')
      .doc(userID)
      .update({
        'ButtonColor': newButtonColor ?? 0xFFEB585A,
      });
  }
}